# ***************************************************************************
#
# Copyright (c) 2002 - 2012 Novell, Inc.
# All Rights Reserved.
#
# This program is free software; you can redistribute it and/or
# modify it under the terms of version 2 of the GNU General Public License as
# published by the Free Software Foundation.
#
# This program is distributed in the hope that it will be useful,
# but WITHOUT ANY WARRANTY; without even the implied warranty of
# MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.   See the
# GNU General Public License for more details.
#
# You should have received a copy of the GNU General Public License
# along with this program; if not, contact Novell, Inc.
#
# To contact Novell about this file by physical or electronic mail,
# you may find current contact information at www.novell.com
#
# ***************************************************************************
# File:  modules/PackageSystem.ycp
# Package:  yast2
# Summary:  Packages manipulation (system)
# Authors:  Martin Vidner <mvidner@suse.cz>
#    Michal Svec <msvec@suse.cz>
# Flags:  Stable
#
# Debian 12 port: this module no longer uses libzypp (Pkg) nor rpm.
# Queries go to dpkg-query / apt-cache, changes to apt-get. SUSE package
# names used by YaST modules are translated to Debian names (DEBIAN_NAMES).
# The public API (published functions) is unchanged.
require "yast"
require "shellwords"

module Yast
  class PackageSystemClass < Module
    include Yast::Logger

    # SUSE package name => Debian package name (nil: no Debian equivalent,
    # the package is then reported as neither installed nor available).
    DEBIAN_NAMES = {
      "NetworkManager"   => "network-manager",
      "wpa_supplicant"   => "wpasupplicant",
      "wicked"           => nil,
      "sysconfig"        => nil,
      "sysconfig-netconfig" => nil,
      "kvm"              => "qemu-system-x86",
      "qemu"             => "qemu-system-x86",
      "xen"              => "xen-hypervisor-common",
      "ndiswrapper"      => nil,
      "dhcp-client"      => "isc-dhcp-client",
      "iputils"          => "iputils-ping",
      "net-tools-deprecated" => "net-tools",
      "openssh"          => "openssh-server",
      "xorg-x11-Xvnc"    => "tigervnc-standalone-server",
      "gpg2"             => "gpg",
      # time synchronization: systemd-timesyncd is Debian's default service
      "chrony"           => "systemd-timesyncd",
      "yast2-ntp-client" => "yast2-ntp-client-deb12",
      "yast2-country"    => "yast2-country-deb12",
      # system log: the systemd journal (no /var/log/messages on Debian)
      "yast2-journal"    => "yast2-journal-deb12"
    }.freeze

    APT_ENV = "DEBIAN_FRONTEND=noninteractive LC_ALL=C".freeze

    def main
      textdomain "base"

      Yast.import "Mode"
      Yast.import "Report"
      Yast.import "Stage"
      Yast.import "CommandLine"

      # Was last operation canceled?
      #
      # Used to enhance the exit status to distinguish between package
      # installation fail and installation canceled by user, as in the second
      # case doesn't make much sense to display any error
      # Is set to true when user canceled package installation, from
      # PackageSystem::* functions
      @last_op_canceled = false

      # "apt-get update" already run in this session?
      @apt_updated = false

      Yast.include self, "packages/common.rb"
    end

    # Translate a SUSE package name into the Debian one.
    # @return [String, nil] nil when the package has no Debian equivalent
    def debian_name(package)
      return package unless DEBIAN_NAMES.key?(package)

      DEBIAN_NAMES[package]
    end

    # Kept for API compatibility: there is no libzypp target to initialize.
    def EnsureTargetInit
      nil
    end

    # Kept for API compatibility: apt sources need no initialization.
    def EnsureSourceInit
      nil
    end

    def DoInstall(packages)
      DoInstallAndRemove(deep_copy(packages), [])
    end

    def DoRemove(packages)
      DoInstallAndRemove([], deep_copy(packages))
    end

    # Install and remove requested packages with apt-get
    # @note Recommends are installed (apt default), like the SUSE version
    #   installs soft dependencies.
    # @param toinstall [Array<String>] the list of package to install (package names)
    # @param toremove [Array<String>] the list of package to remove (package names)
    # @return [Boolean] `true`` on success, `false` on error
    def DoInstallAndRemove(toinstall, toremove)
      @last_op_canceled = false
      install = translate_all(toinstall)
      remove = translate_all(toremove)
      return false if install.nil? || remove.nil?
      return true if install.empty? && remove.empty?

      apt_update unless install.all? { |p| PackageAvailable(p) }

      unless install.empty?
        return false unless apt_get("install", install)
      end
      unless remove.empty?
        return false unless apt_get("remove", remove)
      end

      # a package was installed, may be that there is a new yast agent
      SCR.RegisterNewAgents unless install.empty?
      true
    end

    # Is a package available? (an installable candidate, or a package
    # providing it)
    # @return true if yes (nil = no package source available)
    def Available(package)
      name = debian_name(package)
      return false if name.nil?
      return true if PackageAvailable(name)

      out = bash_output("#{APT_ENV} apt-cache showpkg #{name.shellescape}")
      reverse = out["stdout"].to_s.split("Reverse Provides:", 2)[1].to_s
      !reverse.strip.empty?
    end

    # Is a package provided in the system? Is there any installed package providing 'package'?
    #
    # @param package [String] name of the package to check if provided
    # @return [Boolean] whether the package is provided in the system or not
    def Installed(package)
      name = debian_name(package)
      if name.nil?
        log.info "Package #{package} has no Debian equivalent: not installed"
        return false
      end
      return true if PackageInstalled(name)

      # virtual package: is it in the Provides of an installed package?
      out = bash_output("#{APT_ENV} dpkg-query -W -f='${db:Status-Abbrev}|${Provides}\\n' 2>/dev/null")
      provided = out["stdout"].to_s.each_line.any? do |line|
        status, provides = line.chomp.split("|", 2)
        next false unless status.to_s.start_with?("ii")

        provides.to_s.split(",").map { |p| p.strip.split(" ").first }.include?(name)
      end
      log.info "Query installed package #{package} (#{name}): provided=#{provided}"
      provided
    end

    # Is a package installed? Checks only the package name in contrast to Installed() function.
    # @return true if yes
    def PackageInstalled(package)
      name = debian_name(package)
      return false if name.nil?

      out = bash_output("#{APT_ENV} dpkg-query -W -f='${db:Status-Abbrev}' #{name.shellescape} 2>/dev/null")
      out["exit"] == 0 && out["stdout"].to_s.start_with?("ii")
    end

    # Is a package available? Checks only package name, not list of provides.
    # @return true if yes (nil = no package source available)
    def PackageAvailable(package)
      name = debian_name(package)
      return false if name.nil?

      out = bash_output("#{APT_ENV} apt-cache policy #{name.shellescape}")
      candidate = out["stdout"].to_s[/^\s*Candidate:\s*(\S+)/, 1]
      !candidate.nil? && candidate != "(none)"
    end

    # Check if packages are installed
    #
    # Install them if they are not and user approves installation
    #
    # @param a list of packages to check (and install)
    # @return [Boolean] true if installation succeeded or packages were installed,
    # false otherwise
    def CheckAndInstallPackages(packages)
      log.warn "DEPRECATED: call Package.CheckAndInstallPackages instead"
      Yast.import "Package"
      Package.CheckAndInstallPackages(packages)
    end

    # Check if packages are installed
    #
    #
    # Install them if they are not and user approves installation
    # If installation fails (or wasn't allowed), ask user if he wants to continue
    #
    # @param [Array<String>] packages a list of packages to check (and install)
    # @return [Boolean] true if installation succeeded, packages were installed
    # before or user decided to continue, false otherwise
    def CheckAndInstallPackagesInteractive(packages)
      log.warn "DEPRECATED: call Package.CheckAndInstallPackagesInteractive instead"
      Yast.import "Package"
      Package.CheckAndInstallPackagesInteractive(packages)
    end

    # On Debian the kernel modules are shipped with the linux-image-* package:
    # nothing to install as long as a kernel is installed.
    def InstallKernel(kernel_modules)
      log.info "InstallKernel(#{kernel_modules}): modules come with linux-image, nothing to do"
      true
    end

    publish function: :Available, type: "boolean (string)"
    publish function: :Installed, type: "boolean (string)"
    publish function: :DoInstall, type: "boolean (list <string>)"
    publish function: :DoRemove, type: "boolean (list <string>)"
    publish function: :DoInstallAndRemove, type: "boolean (list <string>, list <string>)"
    publish function: :AvailableAll, type: "boolean (list <string>)"
    publish function: :AvailableAny, type: "boolean (list <string>)"
    publish function: :InstalledAll, type: "boolean (list <string>)"
    publish function: :InstalledAny, type: "boolean (list <string>)"
    publish function: :InstallMsg, type: "boolean (string, string)"
    publish function: :InstallAllMsg, type: "boolean (list <string>, string)"
    publish function: :InstallAnyMsg, type: "boolean (list <string>, string)"
    publish function: :RemoveMsg, type: "boolean (string, string)"
    publish function: :RemoveAllMsg, type: "boolean (list <string>, string)"
    publish function: :Install, type: "boolean (string)"
    publish function: :InstallAll, type: "boolean (list <string>)"
    publish function: :InstallAny, type: "boolean (list <string>)"
    publish function: :Remove, type: "boolean (string)"
    publish function: :RemoveAll, type: "boolean (list <string>)"
    publish function: :LastOperationCanceled, type: "boolean ()"
    publish function: :EnsureTargetInit, type: "void ()"
    publish function: :EnsureSourceInit, type: "void ()"
    publish function: :PackageInstalled, type: "boolean (string)"
    publish function: :PackageAvailable, type: "boolean (string)"
    publish function: :CheckAndInstallPackages, type: "boolean (list <string>)"
    publish function: :CheckAndInstallPackagesInteractive, type: "boolean (list <string>)"
    publish function: :InstallKernel, type: "boolean (list <string>)"

  private

    def bash_output(cmd)
      SCR.Execute(path(".target.bash_output"), cmd) || {}
    end

    # @return [Array<String>, nil] nil (and an error report) when a package
    #   has no Debian equivalent
    def translate_all(packages)
      missing = packages.select { |p| debian_name(p).nil? }
      unless missing.empty?
        Report.Error(
          # TRANSLATORS: %s is a list of package names
          format(_("These packages have no Debian equivalent: %s"), missing.join(", "))
        )
        return nil
      end
      packages.map { |p| debian_name(p) }.uniq
    end

    def apt_update
      return if @apt_updated

      log.info "Running apt-get update"
      out = bash_output("#{APT_ENV} apt-get -q update 2>&1")
      log.warn "apt-get update failed: #{out["stdout"]}" if out["exit"] != 0
      @apt_updated = true
    end

    # Runs apt-get <action> on packages; output is logged, errors reported.
    def apt_get(action, packages)
      cmd = "#{APT_ENV} apt-get -y -q #{action} #{packages.map(&:shellescape).join(" ")} 2>&1"
      log.info "Running: #{cmd}"
      out = bash_output(cmd)
      log.info "apt-get #{action} exit=#{out["exit"]}\n#{out["stdout"]}"
      return true if out["exit"] == 0

      tail = out["stdout"].to_s.lines.last(15).join
      Report.Error(
        # TRANSLATORS: %1 is install/remove, %2 the apt-get output
        Builtins.sformat(_("apt-get %1 failed:\n%2"), action, tail)
      )
      false
    end
  end

  PackageSystem = PackageSystemClass.new
  PackageSystem.main
end
