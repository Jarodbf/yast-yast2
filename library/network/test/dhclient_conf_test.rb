#!/usr/bin/env rspec

# Copyright (c) [2026] Debian 12 port of YaST
#
# This program is free software; you can redistribute it and/or modify it
# under the terms of version 2 of the GNU General Public License as published
# by the Free Software Foundation.

require_relative "test_helper"
require "network/debian/dhclient_conf"
require "tmpdir"

describe Network::Debian::DhclientConf do
  subject(:conf) { described_class.new(root: root) }

  let(:root) { Dir.mktmpdir }
  let(:conf_path) { File.join(root, "etc/dhcp/dhclient.conf") }
  let(:hook_path) { File.join(root, "etc/dhcp/dhclient-enter-hooks.d/yast-no-default-route") }

  # the Debian 12 default dhclient.conf (comments shortened)
  let(:debian_conf) do
    <<~CONF
      # Configuration file for /sbin/dhclient.
      #send host-name "andare.fugue.com";
      option rfc3442-classless-static-routes code 121 = array of unsigned integer 8;

      send host-name = gethostname();
      request subnet-mask, broadcast-address, time-offset, routers,
      \tdomain-name, domain-name-servers, domain-search, host-name,
      \trfc3442-classless-static-routes, ntp-servers;
    CONF
  end

  before do
    FileUtils.mkdir_p(File.dirname(conf_path))
    File.write(conf_path, debian_conf)
  end

  after { FileUtils.remove_entry(root) }

  describe "#read" do
    it "reads the Debian defaults: hostname sent, no client id, default route" do
      expect(conf.read).to eq(
        "DHCLIENT_CLIENT_ID"         => "",
        "DHCLIENT_HOSTNAME_OPTION"   => "AUTO",
        "DHCLIENT_SET_DEFAULT_ROUTE" => true
      )
    end

    it "reads a fixed hostname and a client id (comments are ignored)" do
      File.write(conf_path, debian_conf.sub("send host-name = gethostname();",
        "send host-name \"web1\";\nsend dhcp-client-identifier \"web1-id\";"))
      expect(conf.read).to include("DHCLIENT_HOSTNAME_OPTION" => "web1", "DHCLIENT_CLIENT_ID" => "web1-id")
    end

    it "reads 'no default route' from the YaST hook" do
      FileUtils.mkdir_p(File.dirname(hook_path))
      File.write(hook_path, described_class::HOOK_CONTENT)
      expect(conf.read["DHCLIENT_SET_DEFAULT_ROUTE"]).to eq(false)
    end
  end

  describe "#write" do
    def settings(changes = {})
      conf.read.merge(changes)
    end

    it "does not touch dhclient.conf when nothing changed" do
      conf.write(settings)
      expect(File.read(conf_path)).to eq(debian_conf)
      expect(File.exist?(hook_path)).to eq(false)
    end

    it "replaces the hostname line in place and keeps the rest of the file" do
      conf.write(settings("DHCLIENT_HOSTNAME_OPTION" => "web1"))
      expect(File.read(conf_path)).to eq(
        debian_conf.sub("send host-name = gethostname();", "send host-name \"web1\";")
      )
    end

    it "removes the hostname line when no hostname must be sent" do
      conf.write(settings("DHCLIENT_HOSTNAME_OPTION" => ""))
      content = File.read(conf_path)
      expect(content).to_not match(/^send host-name/)
      expect(content).to include("#send host-name \"andare.fugue.com\";")
    end

    it "adds a client identifier, quoted or in hexadecimal" do
      conf.write(settings("DHCLIENT_CLIENT_ID" => "web1-id"))
      expect(File.read(conf_path)).to include("send dhcp-client-identifier \"web1-id\";\n")
      conf.write(settings("DHCLIENT_CLIENT_ID" => "01:52:54:00:12:34:56"))
      content = File.read(conf_path)
      expect(content).to include("send dhcp-client-identifier 01:52:54:00:12:34:56;\n")
      expect(content.scan("dhcp-client-identifier").size).to eq(1)
    end

    it "writes and removes the 'no default route' hook" do
      conf.write(settings("DHCLIENT_SET_DEFAULT_ROUTE" => false))
      expect(File.read(hook_path)).to include("unset new_routers")
      conf.write(settings("DHCLIENT_SET_DEFAULT_ROUTE" => true))
      expect(File.exist?(hook_path)).to eq(false)
    end
  end
end
