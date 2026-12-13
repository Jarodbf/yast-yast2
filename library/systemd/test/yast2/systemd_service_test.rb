#!/usr/bin/env rspec

require_relative "../test_helper"

module Yast2
  describe Systemd::Service do
    include SystemdServiceStubs

    before do
      stub_services
    end

    describe ".find" do
      it "returns the service unit object specified in parameter" do
        ["sshd", "sshd.service"].each do |service_name|
          service = Systemd::Service.find(service_name)
          expect(service).to be_a(Systemd::Unit)
          expect(service.unit_type).to eq("service")
          expect(service.unit_name).to eq("sshd")
        end
      end

      context "when the service does not exist" do
        before do
          properties = OpenStruct.new(
            stdout: "", stderr: "Unit unknown.service could not be found.", exit: 1
          )
          allow_any_instance_of(Systemd::UnitProperties)
            .to receive(:load_systemd_properties)
            .and_return(properties)
        end

        it "returns nil" do
          service = Systemd::Service.find("another")
          expect(service).to be_nil
        end
      end
    end

    describe ".build" do
      it "returns the service unit object specified in parameter" do
        ["sshd", "sshd.service"].each do |service_name|
          service = Systemd::Service.build(service_name)
          expect(service).to be_a(Systemd::Unit)
          expect(service.unit_type).to eq("service")
          expect(service.unit_name).to eq("sshd")
        end
      end

      it "returns a service instance even if the real service does not exist" do
        stub_services(service: "unknown")
        service = Systemd::Service.build("unknown")
        expect(service.name).to eq("unknown")
      end
    end

    describe ".find!" do
      it "returns the service unit object specified in parameter" do
        service = Systemd::Service.find("sshd")
        expect(service).to be_a(Systemd::Unit)
        expect(service.unit_type).to eq("service")
        expect(service.unit_name).to eq("sshd")
      end

      it "raises Systemd::ServiceNotFound error if unit does not exist" do
        stub_services(service: "unknown")
        expect { Systemd::Service.find!("unknown") }.to raise_error(Systemd::ServiceNotFound)
      end
    end

    describe ".find_many" do
      let(:systemctl_show) { OpenStruct.new(stdout: systemctl_stdout, stderr: "", exit: 0) }
      let(:apparmor_double) { double("Service", name: "apparmor") }
      let(:cups_double) { double("Service", name: "cups") }
      let(:systemctl_stdout) do
        File.read(File.join(SYSTEMD_DATA_PATH, "apparmor_and_cups_properties"))
      end

      before do
        allow(Yast2::Systemctl).to receive(:execute).with(
          "show  --property=Id,MainPID,Description,LoadState,ActiveState,SubState," \
          "UnitFileState,UnitFilePreset,FragmentPath,CanReload,Names apparmor.service cups.service"
        ).and_return(systemctl_show)
        allow(Systemd::Service).to receive(:find).with("apparmor", {}).and_return(apparmor_double)
        allow(Systemd::Service).to receive(:find).with("cups", {}).and_return(cups_double)
      end

      it "returns the list of services" do
        services = Systemd::Service.find_many(["apparmor", "cups"])
        expect(services).to contain_exactly(
          an_object_having_attributes("name" => "apparmor"),
          an_object_having_attributes("name" => "cups")
        )
      end

      context "when a service is not found" do
        let(:not_found_double) { double("Service", name: "cups", not_found?: true) }

        before do
          allow(Systemd::Service).to receive(:new).and_call_original
          allow(Systemd::Service).to receive(:new)
            .with("cups.service", anything, anything, anything)
            .and_return(not_found_double)
        end

        it "does not include the not found service" do
          services = Systemd::Service.find_many(["apparmor", "cups"])
          expect(services.map(&:name)).to eq(["apparmor"])
        end
      end

      context "when 'systemctl show' fails to provide services information" do
        let(:systemctl_show) { OpenStruct.new(stdout: "", stderr: "", exit: 1) }

        it "retrieve services information in a one-by-one basis" do
          expect(Systemd::Service.find_many(["apparmor", "cups"]))
            .to eq([apparmor_double, cups_double])
        end
      end

      context "when 'systemctl show' displays some error" do
        let(:systemctl_show) { OpenStruct.new(stdout: "", stderr: "error", exit: 1) }

        it "retrieve services information in a one-by-one basis" do
          expect(Systemd::Service.find_many(["apparmor", "cups"]))
            .to eq([apparmor_double, cups_double])
        end
      end

      # Debian port: fewer systemctl calls, with checks
      context "when the blocks of 'systemctl show' are not in the order asked" do
        let(:systemctl_stdout) do
          File.read(File.join(SYSTEMD_DATA_PATH, "apparmor_and_cups_properties"))
            .split("\n\n").reverse.join("\n\n")
        end

        it "retrieve services information in a one-by-one basis" do
          expect(Systemd::Service.find_many(["apparmor", "cups"]))
            .to eq([apparmor_double, cups_double])
        end
      end

      context "when a name is not a unit name (the '●' of systemctl list-units)" do
        it "leaves it out and reads the others at once" do
          expect(Systemd::Service).to_not receive(:find)
          services = Systemd::Service.find_many(["apparmor", "●", "", "cups"])
          expect(services.map(&:name)).to eq(["apparmor", "cups"])
        end
      end

      context "when some services have no enabled/disabled file state" do
        let(:systemctl_stdout) do
          "Id=a.service\nNames=a.service\nLoadState=loaded\nUnitFileState=static\n\n" \
            "Id=b.service\nNames=b.service\nLoadState=loaded\nUnitFileState=enabled\n\n" \
            "Id=c.service\nNames=c.service\nLoadState=loaded\nUnitFileState=generated\n\n" \
            "Id=d.service\nNames=d.service\nLoadState=not-found\nUnitFileState=\n\n" \
            "Id=e.service\nNames=e.service\nLoadState=loaded\nUnitFileState=enabled-runtime\n"
        end

        before do
          allow(Yast2::Systemctl).to receive(:execute)
            .with(/\Ashow  --property=.* a.service b.service c.service d.service e.service\z/)
            .and_return(systemctl_show)
        end

        let(:is_enabled) { OpenStruct.new(stdout: "enabled\n", stderr: "", exit: 0) }

        it "takes UnitFileState when is-enabled gives the same answer, asks the others at once" do
          expect(Yast2::Systemctl).to receive(:execute)
            .with("is-enabled c.service").once.and_return(is_enabled)
          expect_any_instance_of(Systemd::Unit).to_not receive(:command)
          services = Systemd::Service.find_many(["a", "b", "c", "d", "e"])
          expect(services.map { |s| [s.name, s.enabled?] })
            .to eq([["a", false], ["b", true], ["c", true], ["e", true]])
        end

        context "and 'systemctl is-enabled' gives fewer answers" do
          let(:is_enabled) { OpenStruct.new(stdout: "", stderr: "", exit: 1) }

          it "asks it on its own" do
            allow(Yast2::Systemctl).to receive(:execute)
              .with("is-enabled c.service").and_return(is_enabled)
            asked = []
            allow_any_instance_of(Systemd::Unit).to receive(:command) do |unit, name|
              asked << [unit.unit_name, name]
              state = { "a" => "static", "c" => "enabled" }.fetch(unit.unit_name, "")
              OpenStruct.new(stdout: "#{state}\n", stderr: "", exit: 0)
            end
            services = Systemd::Service.find_many(["a", "b", "c", "d", "e"])
            expect(services.map { |s| [s.name, s.enabled?] })
              .to eq([["a", false], ["b", true], ["c", true], ["e", true]])
            expect(asked).to eq([["c", "is-enabled"]])
          end
        end
      end
    end

    describe ".all" do
      it "returns all supported services found" do
        services = Systemd::Service.all
        expect(services).to be_a(Array)
        expect(services).not_to be_empty
        services.each { |s| expect(s.unit_type).to eq("service") }
      end
    end

    describe "#running?" do
      it "returns true if the service is running" do
        service = Systemd::Service.find "sshd"
        expect(service).to respond_to(:running?)
        expect(service.running?).to eq(true)
      end
    end

    describe "#pid" do
      it "returns the pid of the running service" do
        service = Systemd::Service.find("sshd")
        expect(service).to respond_to(:pid)
        expect(service.pid).not_to be_empty
      end
    end

    context "Start a service on the installation system" do
      it "starts a service with a specialized inst-sys helper if available" do
        allow(File).to receive(:exist?).with("/bin/service_start").and_return(true)
        service = Systemd::Service.find("sshd")
        allow(Yast::SCR).to receive(:Execute).and_return("stderr" => "", "stdout" => "", "exit" => 0)
        expect(service).not_to receive(:command) # Systemd::Unit#command
        expect(service.start).to eq(true)
      end
    end

    context "Restart a service on the installation system" do
      it "restarts a service with a specialized inst-sys helper if available" do
        allow_any_instance_of(Systemd::Service).to receive(:sleep).and_return(1)
        allow(File).to receive(:exist?).with("/bin/service_start").and_return(true)
        service = Systemd::Service.find("sshd")
        allow(Yast::SCR).to receive(:Execute).and_return("stderr" => "", "stdout" => "", "exit" => 0)
        expect(service).to receive(:stop).ordered.and_call_original
        expect(service).to receive(:start).ordered.and_call_original
        expect(service).not_to receive(:command) # Systemd::Unit#command
        expect(service.restart).to eq(true)
      end
    end

    context "Stop a service on the installation system" do
      it "stops a service with a specialized inst-sys helper" do
        allow(File).to receive(:exist?).with("/bin/service_start").and_return(true)
        service = Systemd::Service.find("sshd")
        allow(Yast::SCR).to receive(:Execute).and_return("stderr" => "", "stdout" => "", "exit" => 0)
        expect(service).not_to receive(:command) # Systemd::Unit#command
        expect(service.stop).to eq(true)
      end
    end

    describe "#socket" do
      subject(:service) { Systemd::Service.find(service_name) }
      let(:service_name) { "sshd" }
      let(:socket) { instance_double(Systemd::Socket) }

      it "returns the socket for the service" do
        expect(Systemd::Socket).to receive(:for_service).with(service_name)
          .and_return(socket)
        expect(service.socket).to eq(socket)
      end

      it "asks for the socket only once" do
        expect(Systemd::Socket).to receive(:for_service).with(service_name)
          .and_return(socket).once
        expect(service.socket).to eq(socket)
        expect(service.socket).to eq(socket)
      end

      context "when no associated socket is found" do
        before do
          allow(Systemd::Socket).to receive(:for_service).with(service_name)
            .and_return(nil)
        end

        it "returns nil" do
          expect(service.socket).to be_nil
        end
      end
    end

    describe "#socket?" do
      subject(:service) { Systemd::Service.find("sshd") }

      before do
        allow(service).to receive(:socket).and_return(socket)
      end

      context "when there is an associated socket" do
        let(:socket) { instance_double(Systemd::Socket) }

        it "returns true" do
          expect(service.socket?).to eq(true)
        end
      end

      context "when there is no associated socket" do
        let(:socket) { nil }

        it "returns false" do
          expect(service.socket?).to eq(false)
        end
      end
    end
  end
end
