# Copyright (c) [2026] Debian 12 port of YaST
#
# This program is free software; you can redistribute it and/or modify it
# under the terms of version 2 of the GNU General Public License as published
# by the Free Software Foundation.
#
# This program is distributed in the hope that it will be useful, but WITHOUT
# ANY WARRANTY; without even the implied warranty of MERCHANTABILITY or
# FITNESS FOR A PARTICULAR PURPOSE.  See the GNU General Public License for
# more details.

require "yast"
require "fileutils"

module Network
  module Debian
    # The DHCP client options of yast2 lan (Global Options tab) for the
    # Debian DHCP client (isc-dhcp-client), instead of SUSE's
    # /etc/sysconfig/network/dhcp:
    #
    # | SUSE variable              | Debian                                               |
    # |----------------------------|------------------------------------------------------|
    # | DHCLIENT_CLIENT_ID         | send dhcp-client-identifier "..."; (dhclient.conf)   |
    # | DHCLIENT_HOSTNAME_OPTION   | AUTO: send host-name = gethostname();                |
    # |                            | name: send host-name "name";  empty: no line         |
    # | DHCLIENT_SET_DEFAULT_ROUTE | false: enter hook that drops the routers option      |
    #
    # Only the lines YaST manages are changed in dhclient.conf; the rest of
    # the file is kept as it is.
    class DhclientConf
      include Yast::Logger

      CONF = "/etc/dhcp/dhclient.conf".freeze
      NO_DEFAULT_ROUTE_HOOK = "/etc/dhcp/dhclient-enter-hooks.d/yast-no-default-route".freeze

      CLIENT_ID = /^\s*send\s+dhcp-client-identifier\s+(.+?)\s*;\s*$/.freeze
      HOSTNAME_AUTO = /^\s*send\s+host-name\s*=\s*gethostname\s*\(\s*\)\s*;\s*$/.freeze
      HOSTNAME_FIXED = /^\s*send\s+host-name\s+"([^"]*)"\s*;\s*$/.freeze
      HEX_ID = /\A(\h{1,2}:)+\h{1,2}\z/.freeze

      HOOK_CONTENT = <<~HOOK.freeze
        # Written by YaST (yast2 lan, "Change Default Route via DHCP" unchecked):
        # ignore the default gateway (routers option) sent by the DHCP server.
        unset new_routers
      HOOK

      # @param root [String] root directory (for tests or chroots)
      def initialize(root: "/")
        @root = root
      end

      # @return [Hash{String => Object}] the DHCLIENT_* settings
      def read
        lines = conf_lines
        {
          "DHCLIENT_CLIENT_ID"         => client_id(lines),
          "DHCLIENT_HOSTNAME_OPTION"   => hostname_option(lines),
          "DHCLIENT_SET_DEFAULT_ROUTE" => !File.exist?(real_path(NO_DEFAULT_ROUTE_HOOK))
        }
      end

      # Writes the settings that changed
      #
      # @param settings [Hash{String => Object}] DHCLIENT_* settings
      def write(settings)
        current = read
        write_conf(settings, current)
        write_hook(settings["DHCLIENT_SET_DEFAULT_ROUTE"] != false)
      end

    private

      attr_reader :root

      def client_id(lines)
        value = lines.map { |l| l[CLIENT_ID, 1] }.compact.last
        value.to_s.delete_prefix('"').delete_suffix('"')
      end

      def hostname_option(lines)
        line = lines.reverse.find { |l| l.match?(HOSTNAME_AUTO) || l.match?(HOSTNAME_FIXED) }
        return "" unless line
        return "AUTO" if line.match?(HOSTNAME_AUTO)

        line[HOSTNAME_FIXED, 1]
      end

      def write_conf(settings, current)
        id = settings.fetch("DHCLIENT_CLIENT_ID", current["DHCLIENT_CLIENT_ID"]).to_s.strip
        host = settings.fetch("DHCLIENT_HOSTNAME_OPTION", current["DHCLIENT_HOSTNAME_OPTION"]).to_s.strip
        return if id == current["DHCLIENT_CLIENT_ID"] && host == current["DHCLIENT_HOSTNAME_OPTION"]

        lines = conf_lines
        lines = replace_statement(lines, CLIENT_ID, id.empty? ? nil : client_id_line(id))
        lines = replace_statement(lines, [HOSTNAME_AUTO, HOSTNAME_FIXED], hostname_line(host))
        write_file(CONF, lines.join("\n") + "\n")
      end

      def client_id_line(id)
        value = id.match?(HEX_ID) ? id : "\"#{id}\""
        "send dhcp-client-identifier #{value};"
      end

      def hostname_line(host)
        return nil if host.empty?
        return "send host-name = gethostname();" if host.casecmp?("AUTO")

        "send host-name \"#{host}\";"
      end

      # Replaces the statement(s) matching the patterns by new_line (where
      # the first one was, or after the leading comments), or removes them
      def replace_statement(lines, patterns, new_line)
        patterns = Array(patterns)
        index = lines.index { |l| patterns.any? { |p| l.match?(p) } }
        lines = lines.reject { |l| patterns.any? { |p| l.match?(p) } }
        return lines if new_line.nil?

        index ||= lines.index { |l| !l.strip.empty? && !l.lstrip.start_with?("#") } || lines.size
        lines.insert(index, new_line)
      end

      def write_hook(default_route)
        path = real_path(NO_DEFAULT_ROUTE_HOOK)
        if default_route
          return unless File.exist?(path)

          File.delete(path)
          log.info "dhclient: default route via DHCP allowed (#{NO_DEFAULT_ROUTE_HOOK} removed)"
        else
          return if File.exist?(path) && File.read(path) == HOOK_CONTENT

          write_file(NO_DEFAULT_ROUTE_HOOK, HOOK_CONTENT)
        end
      end

      def conf_lines
        path = real_path(CONF)
        File.exist?(path) ? File.read(path).split("\n") : []
      end

      def write_file(path, content)
        real = real_path(path)
        FileUtils.mkdir_p(File.dirname(real))
        File.write(real, content)
        log.info "dhclient: wrote #{path}"
      end

      def real_path(path)
        (root == "/") ? path : File.join(root, path)
      end
    end
  end
end
