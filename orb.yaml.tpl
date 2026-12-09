orb:
  config_manager:
    active: local
  backends:
    common:
      diode:
        #dry_run: True
        #dry_run_output_dir: /opt/orb
        target: $${DIODE_SERVER}
        client_id: $${DIODE_CLIENT_ID}
        client_secret: $${DIODE_CLIENT_SECRET}
        agent_name: orb1
    network_discovery:
    device_discovery:
    snmp_discovery:
    worker:
  secrets_manager:
    active: vault
    sources:
      vault:
        address: "http://VAULTIP:8200"
        auth: token
        auth_args:
          token: "dev-only-token"
  policies:
    network_discovery:
      network_policy:
        config:
        scope:
          targets: 
            - ${public_subnet}
          fast_mode: True
          timing: 5
%{ if enable_c8kv || enable_clab ~}
    device_discovery:
      device_policy:
        config:
          defaults:
            site: cloud-lab
        scope:
%{ if enable_c8kv ~}
          - driver: ios
            hostname: ${c8kv_ip}
            username: iosuser
            password: "$${vault://secret/cisco/v8000/password}"
%{ endif ~}
%{ if enable_clab ~}
          - driver: eos
            hostname: 172.20.20.11-12
            username: admin
            password: "$${vault://secret/arista/ceos/password}"
            override_defaults:
              role: spine
          - driver: eos
            hostname: 172.20.20.13-14
            username: admin
            password: "$${vault://secret/arista/ceos/password}"
            override_defaults:
              role: leaf
%{ endif ~}
%{ endif ~}
#    snmp_discovery:
#      snmp_policy:
#        config:
#        scope:
#          targets:
#            - host: "${c8kv_ip}"
#          authentication:
#            protocol_version: "SNMPv2c"
#            community: "public"
%{ if enable_msft_dns_dhcp ~}
    worker:
      msft_dns_worker:
        config:
          package: nbl_msft_dns
          MSFT_DNS_HOST: "${msft_dns_dhcp_ip}"
          MSFT_DNS_USERNAME: ".\\svc-netbox"
          MSFT_DNS_PASSWORD: "NetBoxDHCP123!"
          MSFT_DNS_PORT: 5985
          MSFT_DNS_USE_SSL: false
          MSFT_DNS_VERIFY_SSL: false
        scope:
      msft_dhcp_worker:
        config:
          package: nbl_msft_dhcp
          MSFT_DHCP_HOST: "${msft_dns_dhcp_ip}"
          MSFT_DHCP_USERNAME: ".\\svc-netbox"
          MSFT_DHCP_PASSWORD: "NetBoxDHCP123!"
          MSFT_DHCP_PORT: 5985
          MSFT_DHCP_USE_SSL: false
          MSFT_DHCP_VERIFY_SSL: false
        scope:
%{ endif ~}