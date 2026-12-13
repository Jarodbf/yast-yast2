require "shellwords"
require "yast2/systemctl"
require "yast2/systemd/unit_prop_map"
require "yast2/systemd/unit_properties"
require "yast2/systemd/unit_installation_properties"

require "ostruct"

module Yast2
  module Systemd
    ###
    #  Use this class always as a parent class for implementing various systemd units.
    #  Do not use it directly for ad-hoc implementation of systemd units.
    #
    #  @example Create a systemd service unit
    #
    #     class Service < Yast2::Systemd::Unit
    #       SUFFIX = ".service"
    #       PROPMAP = {
    #         before: "Before"
    #       }
    #
    #       def initialize service_name, propmap={}
    #         service_name += SUFFIX unless service_name.end_with?(SUFFIX)
    #         super(service_name, PROPMAP.merge(propmap))
    #       end
    #
    #       def before
    #         properties.before.split
    #       end
    #     end
    #
    #     service = Service.new('sshd')
    #
    #     service.before # ['shutdown.target', 'multi-user.target']
    #
    class Unit
      Yast.import "Stage"
      Yast.import "Systemd"
      include Yast::Logger

      SUPPORTED_TYPES = %w[service socket target].freeze

      # with ruby 2.4 delegating ostruct with Forwardable start to write warning
      # so define it manually (bsc#1049433)
      FORWARDED_METHODS = [
        :id,
        :path,
        :description,
        :active?,
        :enabled?,
        :loaded?,
        :active_state,
        :sub_state,
        :can_reload?,
        :not_found?,
        :preset_enabled?
      ].freeze

      private_constant :FORWARDED_METHODS

      FORWARDED_METHODS.each { |m| define_method(m) { properties.public_send(m) } }

      # @return [String] eg. "apache2"
      #   (the canonical one, may be different from unit_name)
      attr_reader :name
      # @return [String] eg. "apache2"
      attr_reader :unit_name
      # @return [String] eg. "service"
      attr_reader :unit_type
      # @return [Yast2::Systemd::UnitPropMap]
      attr_reader :propmap
      # @return [String]
      #   eg "Failed to get properties: Unit name apache2@.service is not valid."
      attr_reader :error
      # @return [Yast2::Systemd::UnitProperties]
      attr_reader :properties

      # A systemd unit name (systemd.unit(5)): a non-empty name and a type
      VALID_UNIT_NAME = /\A[A-Za-z0-9:_.\\@-]+\.[a-z]+\z/.freeze

      # UnitFileState values for which `systemctl is-enabled` gives the same
      # answer, or another one that is not "enabled" either ("alias" for
      # "static"): it computes the same state; it only differs for SysV
      # init scripts ("generated"), and for transient units
      SAME_AS_IS_ENABLED = %w[static indirect alias masked masked-runtime
                              linked linked-runtime enabled-runtime].freeze

      class << self
        # Debian port: reads many units with one `systemctl show` (and at
        # most one `systemctl is-enabled`) instead of two calls per unit
        # (each about 50 ms: 20 s to open the services manager on a PC).
        #
        # Names systemd would refuse are left out (the "●" that
        # `systemctl list-units` puts before not-found units, an empty name,
        # templates like "foo@.target"): asked one by one, they are not
        # found either.
        #
        # @param full_unit_names [Array<String>] eg ["foo.service"]
        # @param propmap [Yast2::Systemd::UnitPropMap]
        # @return [Array<Unit>,nil] the units, in the same order, the not
        #   found ones included; nil when systemctl's answer cannot be
        #   matched up with the names (the caller then reads them one by one)
        def read_many(full_unit_names, propmap = UnitPropMap.new)
          names, left_out = full_unit_names.partition do |n|
            VALID_UNIT_NAME.match?(n) && !n.include?("@.")
          end
          log.info "Left out of the batch: #{left_out.inspect}" unless left_out.empty?
          return [] if names.empty?

          props = (UnitPropMap::DEFAULT.merge(propmap).values + ["Names"]).uniq.join(",")
          # (quoted: instance names have "\\x2d" in them)
          out = Systemctl.execute("show  --property=#{props} #{names.shelljoin}")
          log.error "returned #{out.exit}, #{out.stderr}" unless out.exit.zero? && out.stderr.empty?
          texts = out.stdout.split("\n\n")
          return nil unless names.size == texts.size && names_match?(names, texts)

          states = enabled_states(names, texts)
          names.zip(texts).map do |name, text|
            new(name, propmap.dup, text, states[name])
          end
        rescue Yast2::Systemctl::Error => e
          log.error "systemctl show failed: #{e.message}"
          nil
        end

      private

        # Whether each block of `systemctl show` is the one of the unit asked
        # for at the same place ("Names" also lists the aliases; names with
        # a backslash are quoted: Names="foo@a\\x2db.target")
        def names_match?(names, texts)
          names.zip(texts).all? do |name, text|
            text[/^Names=(.*)$/, 1].to_s.shellsplit.include?(name)
          rescue ArgumentError # unbalanced quotes
            false
          end
        end

        # The answer of `systemctl is-enabled` for the units whose
        # UnitFileState is not enabled/disabled: taken from UnitFileState
        # when it is the same answer, asked in one call for the others
        # (SysV scripts...).
        #
        # @return [Hash<String,String>] state by unit name; a unit missing
        #   (an answer that cannot be matched up) then asks on its own
        def enabled_states(names, texts)
          known = {}
          wanted = names.zip(texts).each_with_object([]) do |(name, text), memo|
            state = text[/^UnitFileState=(.*)$/, 1]
            next if UnitProperties::SUPPORTED_STATES.include?(state)

            # not found units: no need to ask
            if text[/^LoadState=(.*)$/, 1] == "not-found" || SAME_AS_IS_ENABLED.include?(state)
              known[name] = state.to_s
            else
              memo << name
            end
          end
          return known if wanted.empty?

          out = Systemctl.execute("is-enabled #{wanted.shelljoin}")
          lines = out.stdout.to_s.lines.map(&:strip)
          if lines.size != wanted.size || lines.any?(&:empty?)
            log.warn "is-enabled: #{lines.size} answers for #{wanted.size} units, asking one by one"
            return known
          end

          known.merge(wanted.zip(lines).to_h)
        rescue Yast2::Systemctl::Error => e
          log.warn "is-enabled failed (#{e.message}), asking one by one"
          known
        end
      end

      # @param full_unit_name [String] eg "foo.service"
      # @param propmap [Yast2::Systemd::UnitPropMap]
      # @param property_text [String,nil]
      #   if provided, use it instead of calling `systemctl show`
      # @param enabled_state [String,nil] answer of `systemctl is-enabled`
      #   when already known (read for many units at once)
      def initialize(full_unit_name, propmap = UnitPropMap.new, property_text = nil,
        enabled_state = nil)
        @unit_name, dot, @unit_type = full_unit_name.rpartition(".")
        raise "Missing unit type suffix" if dot.empty?

        log.warn "Unsupported unit type '#{unit_type}'" unless SUPPORTED_TYPES.include?(unit_type)
        @propmap = propmap.merge!(UnitPropMap::DEFAULT)

        @properties = show(property_text, enabled_state)
        @error = properties.error
        # Id is not present when the unit name is not valid
        @name = id.to_s.split(".").first || unit_name
      end

      # @raise [Yast::SystemctlError] if 'systemctl show' cannot be executed
      def refresh!
        @properties = show
        @error = properties.error
        properties
      end

      # Run 'systemctl show' and parse the unit properties
      #
      # @raise [Yast::SystemctlError] if 'systemctl show' cannot be executed
      #
      # @param property_text [String,nil] if provided, use it instead of calling `systemctl show`
      # @return [Yast2::Systemd::UnitProperties]
      def show(property_text = nil, enabled_state = nil)
        # Using different handler during first stage (installation, update, ...)
        # Avoid to call systemctl when running inside a chroot (bsc#1168849) as
        # it reports an error by default.
        if Yast::WFM.scr_chrooted? || (Yast::Stage.initial && !Yast::Systemd.Running)
          UnitInstallationProperties.new(self)
        else
          UnitProperties.new(self, property_text, enabled_state)
        end
      end

      # @raise [Yast::SystemctlError] if the command cannot be executed
      # @return [String]
      def status
        command("status", options: "2>&1").stdout
      end

      # @raise [Yast::SystemctlError] if the command cannot be executed
      # @return [Boolean] true if the unit was correctly started
      def start
        run_command! { command("start") }
      end

      # @raise [Yast::SystemctlError] if the command cannot be executed
      # @return [Boolean] true if the unit was correctly stopped
      def stop
        run_command! { command("stop") }
      end

      # @raise [Yast::SystemctlError] if the command cannot be executed
      # @return [Boolean] true if the unit was correctly enabled
      def enable
        run_command! { command("enable") }
      end

      # @raise [Yast::SystemctlError] if the command cannot be executed
      # @return [Boolean] true if the unit was correctly disabled
      def disable
        run_command! { command("disable") }
      end

      # @raise [Yast::SystemctlError] if the command cannot be executed
      # @return [Boolean] true if the unit was correctly restarted
      def restart
        run_command! { command("restart") }
      end

      # @raise [Yast::SystemctlError] if the command cannot be executed
      # @return [Boolean] true if the service was correctly restarted
      def try_restart
        run_command! { command("try-restart") }
      end

      # @raise [Yast::SystemctlError] if the command cannot be executed
      # @return [Boolean] true if the unit was correctly reloaded
      def reload
        run_command! { command("reload") }
      end

      # @raise [Yast::SystemctlError] if the command cannot be executed
      # @return [Boolean] true if the unit was correctly reloaded or restarted
      def reload_or_restart
        run_command! { command("reload-or-restart") }
      end

      # @raise [Yast::SystemctlError] if the command cannot be executed
      # @return [Boolean] true if the unit was correctly reloaded or restarted
      def reload_or_try_restart
        run_command! { command("reload-or-try-restart") }
      end

      # Runs a command in the underlying system
      #
      # @raise [Yast::SystemctlError] if the command cannot be executed
      #
      # @param command_name [String]
      # @return [#command, #stdout, #stderr, #exit]
      def command(command_name, options = {})
        command = "#{command_name} #{unit_name}.#{unit_type} #{options[:options]}"
        Systemctl.execute(command)
      end

    private

      # Run a command, pass its stderr to {#error}, {#refresh!}.
      # @yieldreturn [#command,#stdout,#stderr,#exit]
      # @return [Boolean] success? (exit was zero)
      def run_command!
        error.clear
        command_result = yield
        error << command_result.stderr
        refresh!
        command_result.exit.zero?
      end
    end
  end
end
