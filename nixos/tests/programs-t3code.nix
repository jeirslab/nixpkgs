{ pkgs, module }:
let
  base = {
    imports = [ module ];
    programs.t3code = {
      enable = true;
      lockedSettings.enableAgentBrowserAccess = false;
      defaultSettings.defaultRuntimeMode = "auto-accept-edits";
      featureFlags = [ "secret_providers" ];
    };
    services.t3code = {
      enable = true;
      user = "alice";
    };
    systemd.user.services.t3code.serviceConfig.EnvironmentFile = "/run/t3code-test.env";
    users.users.alice.isNormalUser = true;
    systemd.tmpfiles.rules = [ "f /run/t3code-test.env 0400 alice users - EXAMPLE_TOKEN=from-file" ];
  };
in
pkgs.testers.runNixOSTest {
  name = "programs-t3code";
  nodes.machine = {
    imports = [ base ];
    virtualisation.memorySize = 3072;
    specialisation.changed.configuration.programs.t3code.lockedSettings.responseStreamingMode =
      "paragraph";
  };
  testScript = ''
    import json

    settings = "/home/alice/.t3/userdata/settings.json"
    saved = {"responseStreamingMode": "turn", "defaultRuntimeMode": "approval-required"}


    def assert_saved_settings_kept():
        stored = json.loads(machine.succeed(f"cat {settings}"))
        assert {key: stored.get(key) for key in saved} == saved, stored


    show = "su - alice -c 't3 policy show'"

    machine.wait_for_open_port(3773, timeout=600)
    shown = machine.succeed(show)
    print(shown)
    assert "Managed by NixOS (rebuild to change)" in shown
    assert "enableAgentBrowserAccess = false (locked)" in shown
    assert 'defaultRuntimeMode = "auto-accept-edits" (default)' in shown
    machine.wait_until_succeeds(show + " | grep 'loaded this policy'", timeout=300)
    pid = machine.succeed("pgrep -u alice -f 'serve --host 127.0.0.1' | head -n1").strip()
    environ = machine.succeed(f"tr '\\0' '\\n' < /proc/{pid}/environ").splitlines()
    assert "T3CODE_FEATURE_FLAGS=secret_providers" in environ
    assert "EXAMPLE_TOKEN=from-file" in environ
    machine.succeed("su - alice -c 'test $T3CODE_FEATURE_FLAGS = secret_providers'")

    machine.succeed(f"echo '{json.dumps(saved)}' > {settings}.new")
    machine.succeed(f"chown alice:users {settings}.new && mv {settings}.new {settings}")

    with subtest("a rebuild applies the new policy"):
        machine.succeed("/run/booted-system/specialisation/changed/bin/switch-to-configuration test >&2")
        print(machine.succeed(show))
        machine.wait_until_succeeds(show + " | grep 'responseStreamingMode'", timeout=60)
        machine.wait_until_succeeds(show + " | grep 'loaded this policy'", timeout=300)
        assert_saved_settings_kept()

    with subtest("unlocking leaves the user's own values in place"):
        machine.succeed("/run/booted-system/bin/switch-to-configuration test >&2")
        machine.wait_until_fails(show + " | grep 'responseStreamingMode'", timeout=60)
        machine.wait_until_succeeds(show + " | grep 'loaded this policy'", timeout=300)
        assert_saved_settings_kept()
  '';
}
