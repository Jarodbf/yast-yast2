# Debian 12 port: replacement for the libzypp "Pkg" namespace
# (yast2-pkg-bindings), which is not ported to Debian.
#
# Package queries and changes go through PackageSystem (dpkg/apt).
# This module only exists so that the many YaST modules doing
# `Yast.import "Pkg"` at load time keep working. Every call is logged
# with a warning and returns a harmless "empty" value.
require "yast"

module Yast
  class PkgClass < Module
    include Yast::Logger

    # Calls whose callers expect a specific type, not nil.
    EMPTY_LIST = [
      :SourceGetCurrent, :SourceEditGet, :ResolvableProperties, :Resolvables,
      :ResolvableDependencies, :PkgQueryProvides, :GetPackages, :ServiceAliases,
      :SourceGeneralData, :GetAdditionalLocales
    ].freeze
    EMPTY_MAP = [
      :GetSolverFlags, :PkgGetLicensesToConfirm, :TargetGetDU
    ].freeze
    TRUE_CALLS = [
      :Connect, :TargetInit, :TargetInitialize, :TargetLoad, :TargetFinish,
      :SourceStartCache, :SourceRestore, :SourceLoad, :SourceFinishAll,
      :SetSolverFlags, :PkgSolve, :PkgReset, :CallbackInit
    ].freeze
    FALSE_CALLS = [:IsAnyResolvable, :IsProvided, :IsAvailable, :PkgAvailable, :PkgInstalled].freeze

    def main
      log.info "Pkg: libzypp is not available on Debian, using the dpkg/apt replacement"
    end

    def LastError
      "libzypp (Pkg) is not available on Debian; use PackageSystem (apt/dpkg)"
    end

    # Pkg API functions are CamelCase; leave Ruby conversions (to_str,
    # to_ary...) and other lowercase methods to the default behavior.
    def respond_to_missing?(name, include_private = false)
      name.to_s.match?(/\A[A-Z]/) || super
    end

    def method_missing(name, *args, &block)
      return super unless name.to_s.match?(/\A[A-Z]/)

      log.warn "Pkg.#{name}(#{args.inspect[0, 200]}) called: not available on Debian"
      return [] if EMPTY_LIST.include?(name)
      return {} if EMPTY_MAP.include?(name)
      return true if TRUE_CALLS.include?(name)
      return false if FALSE_CALLS.include?(name)
      # Callback* registration functions: accept and ignore
      return nil if name.to_s.start_with?("Callback")

      nil
    end
  end

  Pkg = PkgClass.new
  Pkg.main
end
