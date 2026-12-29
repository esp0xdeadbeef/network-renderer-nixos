#!/usr/bin/env bash
# FS IDs: FS-970 (site FS-030/FS-140), FS-960: protected reservation materialization
# joins identities and publishes DNS without an NSS round trip at boot, and its
# units tolerate the cold emulated-HAT boot before Unbound/Kea depend on them.
set -euo pipefail
repo_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
materializer="${repo_root}/s88/ControlModule/access/render/runtime-reservation-materializer.py"

tmp="$(mktemp -d "${TMPDIR:-/var/tmp}/materializer-contract.XXXXXX")"
trap 'rm -rf "$tmp"' EXIT

# Pick a local group that this unprivileged test process owns, so the
# materializer can chown the DNS fragment to it.
read -r group_name group_gid < <(python3 - <<'PY'
import grp, os
gid = os.getgid()
print(grp.getgrgid(gid).gr_name, gid)
PY
)

# Poison `grp` on PYTHONPATH: the materializer must read /etc/group directly,
# not block on NSS/systemd-userdb when the unit starts.
mkdir -p "${tmp}/pypoison"
cat > "${tmp}/pypoison/grp.py" <<'PY'
def getgrnam(*_args, **_kwargs):
    raise RuntimeError("NSS group lookup is forbidden in the boot-time materializer")
def getgrgid(*_args, **_kwargs):
    raise RuntimeError("NSS group lookup is forbidden in the boot-time materializer")
PY

mkdir -p "${tmp}/devices" "${tmp}/dns" "${tmp}/out"
printf '02:00:00:00:00:10\n' > "${tmp}/devices/dev1"
cat > "${tmp}/template.json" <<'JSON'
{"Dhcp4":{"subnet4":[{"id":1,"subnet":"10.99.0.0/24","pools":[{"pool":"10.99.0.100 - 10.99.0.200"}],"reservations":[{"hw-address":"","ip-address":"10.99.0.50","reservation-handle":"dev1","scope":"test-scope","hostname":"host1"}]}]}}
JSON

export MATERIALIZER_SOURCE="${materializer}"
PYTHONPATH="${tmp}/pypoison" timeout 10 python3 "${materializer}" \
  --family ipv4 --scope test-scope --subnet 10.99.0.0/24 \
  --pool '10.99.0.100 - 10.99.0.200' --source "${tmp}/devices" \
  --template "${tmp}/template.json" --output "${tmp}/out/kea.json" \
  --lease-directory "${tmp}/lease" --dns-output "${tmp}/dns/test-scope.conf" \
  --dns-namespace test.home.arpa. --dns-group "${group_name}" \
  --dns-record-class A --dns-record-class AAAA --dns-record-class PTR

python3 - "${tmp}/out/kea.json" "${tmp}/dns/test-scope.conf" "${group_gid}" "${tmp}/group" <<'PY'
import importlib.util, json, os, pathlib, sys
kea_path, dns_path, gid, tmp_group = sys.argv[1:5]
gid = int(gid)
kea = json.load(open(kea_path, encoding="utf-8"))
res = kea["Dhcp4"]["subnet4"][0]["reservations"][0]
assert res["hw-address"] == "02:00:00:00:00:10", res
assert res["ip-address"] == "10.99.0.50", res
assert "reservation-handle" not in res and "scope" not in res, res
assert kea["Dhcp4"]["subnet4"][0]["reservations-out-of-pool"] is True, kea
dns = pathlib.Path(dns_path).read_text(encoding="utf-8")
assert 'host1.test.home.arpa. IN A 10.99.0.50' in dns, dns
assert 'host1.test.home.arpa. IN PTR' not in dns
assert '10.99.0.50 host1.test.home.arpa.' in dns, dns
assert os.stat(dns_path).st_gid == gid, (os.stat(dns_path).st_gid, gid)
spec = importlib.util.spec_from_file_location(
    "materializer", os.environ["MATERIALIZER_SOURCE"])
mod = importlib.util.module_from_spec(spec)
spec.loader.exec_module(mod)
group_path = pathlib.Path(tmp_group)
group_path.write_text(f"unbound:x:{os.getgid()}:\n", encoding="utf-8")
assert mod.group_id_from_file("unbound", group_path) == os.getgid()
try:
    mod.group_id_from_file("missing-group", group_path)
except mod.ReservationContractError as exc:
    assert "missing-group" in str(exc), exc
else:
    raise AssertionError("missing local group must fail closed")
PY

if PYTHONPATH="${tmp}/pypoison" timeout 10 python3 "${materializer}" \
  --family ipv4 --scope test-scope --subnet 10.99.0.0/24 \
  --pool '10.99.0.100 - 10.99.0.200' --source "${tmp}/devices" \
  --template "${tmp}/template.json" --output "${tmp}/out/missing.json" \
  --lease-directory "${tmp}/lease" --dns-output "${tmp}/dns/missing.conf" \
  --dns-namespace test.home.arpa. --dns-group definitely-missing-group \
  --dns-record-class A >"${tmp}/missing.out" 2>"${tmp}/missing.err"; then
  echo "FAIL materializer accepted a missing local group" >&2
  exit 1
fi
grep -q "definitely-missing-group" "${tmp}/missing.err"

# Cold emulated-HAT boot runs every access scope's materializer at once while the
# guest and its containers are still starting. Under that load the old 120s
# oneshot timeout killed gen-kea before it wrote its outputs (measured 103-122s
# across the neon access scopes), and Unbound/Kea Requires then failed the
# tenant's whole resolver. The unit bound must cover that boot with margin, not
# race it.
cat > "${tmp}/unit-timeout.nix" <<'NIX'
let
  repo = builtins.getEnv "MATERIALIZER_REPO";
  flake = builtins.getFlake ("path:" + repo);
  lib = flake.inputs.nixpkgs.lib;
  pkgs = {
    python3Minimal = "/nix/store/fake-python";
    runtimeShell = "/bin/sh";
    coreutils = "/nix/store/fake-coreutils";
    kea = "/nix/store/fake-kea";
    iproute2 = "/nix/store/fake-iproute2";
    gnugrep = "/nix/store/fake-gnugrep";
    gawk = "/nix/store/fake-gawk";
    nftables = "/nix/store/fake-nftables";
    unbound = "/nix/store/fake-unbound";
    writeText = name: _: "/nix/store/fake-${name}";
    writeShellScript = name: _: "/nix/store/fake-${name}";
  };
  scope = {
    fileStem = "test";
    subnetId = 1;
    subnet = "10.99.0.0/24";
    pool = "10.99.0.100 - 10.99.0.200";
    router = "10.99.0.1";
    dnsServers = [ "10.99.0.1" ];
    domain = "test.home.arpa";
    interfaceName = "test0";
    reservations = [ ];
  };
  v4 = import (repo + "/s88/ControlModule/access/render/kea.nix") { inherit lib pkgs scope; };
  v6 = import (repo + "/s88/ControlModule/access/render/kea-dhcp6.nix") { inherit lib pkgs scope; };
  parse = value:
    if builtins.isInt value then value
    else
      let m = builtins.match "([0-9]+)s" value;
      in if m == null then 0 else builtins.fromJSON (builtins.head m);
in {
  v4Timeout = parse v4.systemd.services."gen-kea-test".serviceConfig.TimeoutStartSec;
  v6Timeout = parse v6.systemd.services."gen-kea-dhcp6-test".serviceConfig.TimeoutStartSec;
}
NIX
timeouts="$(MATERIALIZER_REPO="$repo_root" nix eval --extra-experimental-features 'nix-command flakes' --impure --json --no-write-lock-file --file "${tmp}/unit-timeout.nix")"
python3 - "$timeouts" <<'PY'
import json, sys
r = json.loads(sys.argv[1])
required = 300
for key in ("v4Timeout", "v6Timeout"):
    if r.get(key, 0) < required:
        raise SystemExit(
            f"FAIL gen-kea start timeout {key}={r.get(key)}s < {required}s: "
            "cold HAT boot runs materializers concurrently and exceeded the old 120s bound"
        )
print(f"PASS gen-kea start timeouts cover cold HAT boot ({r['v4Timeout']}s v4, {r['v6Timeout']}s v6)")
PY

echo "PASS runtime reservation materializer (FS-970 local group lookup, identity join, DNS publication, fail-closed)"
