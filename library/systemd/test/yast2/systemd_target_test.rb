#!/usr/bin/env rspec

require_relative "../test_helper"

module Yast2
  describe Systemd::Target do
    include SystemdTargetStubs

    before do
      stub_targets
    end

    describe ".find" do
      it "returns the target unit object specified in parameter" do
        target = Systemd::Target.find("graphical")
        expect(target).not_to be_nil
        expect(target).to be_a(Systemd::Target)
        expect(target.unit_type).to eq("target")
      end

      it "returns nil if the target unit does not exist" do
        stub_targets(target: "unknown")
        target = Systemd::Target.find("unknown")
        expect(target).to be_nil
      end
    end

    describe ".find!" do
      it "returns the target unit object specified in parameter" do
        target = Systemd::Target.find("graphical")
        expect(target).not_to be_nil
        expect(target.unit_type).to eq("target")
      end

      it "raises Systemd::TargetNotFound error if the target unit does not exist" do
        stub_targets(target: "unknown")
        expect { Systemd::Target.find!("unknown") }.to raise_error(Systemd::TargetNotFound)
      end
    end

    describe ".all" do
      it "returns all targets found" do
        targets = Systemd::Target.all
        expect(targets).to be_a(Array)
        expect(targets).not_to be_empty
        expect(targets).not_to include(nil)
        targets.each { |s| expect(s.unit_type).to eq("target") }
      end

      # Debian port: one systemctl call for all of them
      context "when systemctl shows them all at once" do
        let(:show) do
          "Id=graphical.target\nNames=graphical.target default.target\nLoadState=loaded\n" \
            "UnitFileState=static\nAllowIsolate=yes\n\n" \
            "Id=basic.target\nNames=basic.target\nLoadState=loaded\nUnitFileState=static\n" \
            "AllowIsolate=no\n"
        end

        before do
          allow(Yast2::Systemctl).to receive(:target_units)
            .and_return(["graphical.target", "blockdev@.target", "basic.target"])
        end

        context "with an instance name" do
          let(:name) { "blockdev@dev-disk-by\\x2duuid-3A9B\\x2d4861.target" }

          it "quotes it for the shell" do
            allow(Yast2::Systemctl).to receive(:target_units).and_return([name])
            expect(Yast2::Systemctl).to receive(:execute)
              .with(/ blockdev@dev-disk-by\\\\x2duuid-3A9B\\\\x2d4861\.target\z/)
              .and_return(OpenStruct.new(stdout: "Id=#{name}\nNames=\"#{name.gsub("\\", "\\\\\\\\")}\"\n" \
                "LoadState=loaded\n" \
                "UnitFileState=static\nAllowIsolate=no\n", stderr: "", exit: 0))
            expect(Systemd::Target.all.map(&:id)).to eq([name])
          end
        end

        it "reads them with one 'systemctl show', leaving out the templates" do
          expect(Yast2::Systemctl).to receive(:execute)
            .with(/\Ashow  --property=Id,.*,AllowIsolate,Names graphical.target basic.target\z/)
            .once.and_return(OpenStruct.new(stdout: show, stderr: "", exit: 0))
          expect_any_instance_of(Systemd::Unit).to_not receive(:command)
          targets = Systemd::Target.all
          expect(targets.map { |t| [t.name, t.allow_isolate?, t.enabled?] })
            .to eq([["graphical", true, false], ["basic", false, false]])
        end

        it "reads them one by one when the answer does not match the names" do
          allow(Yast2::Systemctl).to receive(:execute).with(/\Ashow  --property=/)
            .and_return(OpenStruct.new(stdout: show.split("\n\n").first, stderr: "", exit: 0))
          expect(Systemd::Target).to receive(:find).with("graphical.target", {}).and_return(:g)
          expect(Systemd::Target).to receive(:find).with("blockdev@.target", {}).and_return(nil)
          expect(Systemd::Target).to receive(:find).with("basic.target", {}).and_return(:b)
          expect(Systemd::Target.all).to eq([:g, :b])
        end
      end
    end

    describe "methods not supported for target units" do
      it "raises NoMethodError for unsupported unit methods" do
        target = Systemd::Target.find("graphical")
        expect(target).not_to be_nil
        expect { target.enable  }.to raise_error(NoMethodError)
        expect { target.disable }.to raise_error(NoMethodError)
        expect { target.start   }.to raise_error(NoMethodError)
        expect { target.stop    }.to raise_error(NoMethodError)
      end
    end

    describe ".get_default" do
      it "returns the unit object of the currently set default target" do
        allow(Systemctl).to receive(:execute).with("get-default").and_return(
          OpenStruct.new("exit" => 0, "stdout" => "graphical.target", "stderr" => "")
        )
        target = Systemd::Target.get_default
        expect(target).not_to be_nil
        expect(target).to be_a(Systemd::Target)
        expect(target.unit_name).to eq("graphical")
      end
    end

    describe ".set_default" do
      it "returns true if the default target has been has for the parameter successfully" do
        expect(Systemctl).to receive(:execute).with("set-default --force graphical.target")
          .and_return(OpenStruct.new("exit" => 0, "stdout" => "", "stderr" => ""))
        expect(Systemd::Target.set_default("graphical")).to eq(true)
      end

      it "returns false if the default target has not been set" do
        stub_targets(target: "unknown")
        expect(Systemd::Target.set_default("unknown")).to eq(false)
      end
    end

    describe "#set_default" do
      it "it returns true if the target unit object has been set as default target" do
        expect(Systemctl).to receive(:execute).with("set-default --force graphical.target")
          .and_return(OpenStruct.new("exit" => 0, "stdout" => "", "stderr" => ""))
        target = Systemd::Target.find("graphical")
        expect(target.set_default).to eq(true)
      end

      it "returns false if the target unit has not been set as default target" do
        stub_targets(target: "network")
        target = Systemd::Target.find("network")
        expect(target.set_default).to eq(false)
      end

      context "when target properties cannot be found out (e.g. in chroot)" do
        it "it returns true if the target unit object has been set as default target" do
          expect(Systemctl).to receive(:execute).with("set-default --force multi-user-in-installation.target")
            .and_return(OpenStruct.new("exit" => 0, "stdout" => "", "stderr" => ""))
          stub_targets(target: "multi-user-in-installation")
          target = Systemd::Target.find("multi-user-in-installation")
          expect(target.set_default).to eq(true)
        end
      end
    end

    describe "#allow_isolate?" do
      it "returns true if the unit is allowed to be isolated" do
        target = Systemd::Target.find("graphical")
        expect(target.allow_isolate?).to eq(true)
      end

      it "returns false if the unit is not allowed to be isolated" do
        stub_targets(target: "network")
        target = Systemd::Target.find("network")
        expect(target.allow_isolate?).to eq(false)
      end

      context "when target properties cannot be found out (e.g. in chroot)" do
        it "returns true" do
          stub_targets(target: "multi-user-in-installation")
          target = Systemd::Target.find("multi-user-in-installation")
          expect(target.allow_isolate?).to eq(true)
        end
      end
    end
  end
end
