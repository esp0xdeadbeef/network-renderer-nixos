#!/usr/bin/env python3
"""Materialize one protected reservation identity set into runtime Kea + DNS.

FS-ID: FS-970
FS-ID: FS-970
FS-ID: FS-970
GAMP-SCOPE: software-module-construction

Runtime counterpart of the SDS-010 "compose public assignment fields with a
protected-source fragment by stable endpoint handle" contract.

The protected source is a site-independent identity registry:

    [ { "id": "l-portal-usb", "mac": "aa:bb:cc:dd:ee:01" },
      { "id": "idrac-m780", "mac": "...", "hostname": "idrac-m780" },
      { "id": "test-raspi", "duid": "...", "iid": "...", "hostname": "test-raspi" } ]

Hostname is optional and secret when present (per-entry).  The public
assignment side arrives in the Kea template as reservations carrying a
"reservation-handle" marker plus the already-resolved address:

    { "hw-address": "", "ip-address": "10.2.8.100", "reservation-handle": "l-portal-usb" }

This materializer joins the two on the handle, fills the selected matcher
(MAC for IPv4, DUID for IPv6), and fails closed on duplicate or missing
identity.  Hostname may be supplied by exactly one of the two sources.
"""

from __future__ import annotations

import argparse
import ipaddress
import json
import os
from pathlib import Path
import re
import sys
import tempfile
from typing import Any


DIAGNOSTIC = "diagnostic.runtime-reservation-secret-record-invalid"
PUBLICATION_HOSTNAME_MISSING = "diagnostic.protected-reservation-name-publication-hostname-missing"
CROSS_IDENTITY_MISMATCH = "diagnostic.protected-reservation-cross-identity-mismatch"
HANDLE_FIELD = "reservation-handle"
DEVICE_FIELDS = {"mac", "duid", "iid"}
HOSTNAME = re.compile(r"^[A-Za-z0-9][A-Za-z0-9._-]*$")
MAC = re.compile(r"^(?:[0-9A-Fa-f]{2}:){5}[0-9A-Fa-f]{2}$")
IID = re.compile(r"^[0-9A-Fa-f]{16}$")
DUID = re.compile(r"^[0-9A-Fa-f]{4,260}$")
DNS_RECORD_CLASSES = {"A", "AAAA", "PTR"}
DNS_NAMESPACE = re.compile(r"^(?:[A-Za-z0-9][A-Za-z0-9_-]*\.)+$")
POOL_RANGE = re.compile(r"^\s*(\S+)\s*-\s*(\S+)\s*$")
GROUP_FILE = Path("/etc/group")


class ReservationContractError(Exception):
    """A protected source failed the redacted runtime contract."""


def require(condition: bool, message: str | None = None) -> None:
    if not condition:
        raise ReservationContractError(message)


def normalized_duid(value: object) -> str:
    require(isinstance(value, str))
    compact = value.replace(":", "").replace("-", "")
    require(len(compact) % 2 == 0 and DUID.fullmatch(compact) is not None)
    return ":".join(
        compact[index : index + 2].lower() for index in range(0, len(compact), 2)
    )


def load_device(path: Path) -> dict[str, Any]:
    """Read one protected device identity record.

    The protected value is either a bare identity string (a MAC for IPv4, a DUID
    for IPv6) or that string followed by an optional second line carrying the
    stable IID. The IID is a protected value in its own right
    (FS-970, "matcher value ... Accepted public inventory
    or protected fragment"), and it cannot be derived from the DUID, so the
    source has to be able to supply it for the join to validate it against the
    reserved address.
    """
    with path.open("r", encoding="utf-8") as source_handle:
        lines = [line.strip() for line in source_handle.read().splitlines()]
    lines = [line for line in lines if line]
    require(lines != [], DIAGNOSTIC)
    raw = lines[0]
    if MAC.fullmatch(raw) is not None:
        record = {"mac": raw.lower()}
    else:
        compact = raw.replace(":", "").replace("-", "")
        require(
            len(compact) % 2 == 0 and DUID.fullmatch(compact) is not None,
            DIAGNOSTIC,
        )
        record = {"duid": raw}
    if len(lines) > 1:
        require(len(lines) == 2, DIAGNOSTIC)
        iid = lines[1].replace(":", "").replace("-", "")
        require(IID.fullmatch(iid) is not None, DIAGNOSTIC)
        record["iid"] = iid
    require(isinstance(record, dict))
    require(set(record).issubset(DEVICE_FIELDS))
    return record


def identity_for_record(family: str, record: dict[str, Any]) -> tuple[str, str | None]:
    """Return (matcher-kind, normalized-identity) for the selected family."""
    if family == "ipv4":
        mac = record.get("mac")
        require(isinstance(mac, str) and MAC.fullmatch(mac) is not None)
        return ("hw-address", mac.lower())
    duid = record.get("duid")
    require(isinstance(duid, str))
    normalized = normalized_duid(duid)
    iid = record.get("iid")
    if iid is not None:
        require(
            isinstance(iid, str)
            and IID.fullmatch(iid.replace(":", "").replace("-", "")) is not None
        )
    return ("duid", normalized)


def materialize_dns_lines(
    namespace: str,
    record_classes: list[str],
    family: str,
    records: list[dict[str, Any]],
) -> tuple[list[str], set[str]]:
    require(DNS_NAMESPACE.fullmatch(namespace) is not None)
    require(record_classes and set(record_classes).issubset(DNS_RECORD_CLASSES))
    require(len(record_classes) == len(set(record_classes)))
    require(family in {"ipv4", "ipv6"})

    lines: list[str] = ["server:"]
    records_by_name: dict[str, dict[int, set[str]]] = {}
    address_owners: dict[str, str] = {}
    dns_ids: set[str] = set()
    for record in records:
        hostname = record.get("hostname")
        if not isinstance(hostname, str) or not hostname:
            raise ReservationContractError(PUBLICATION_HOSTNAME_MISSING)
        require(HOSTNAME.fullmatch(hostname) is not None and "." not in hostname)
        fqdn = f"{hostname}.{namespace}"
        normalized_fqdn = fqdn.lower()
        name_records = records_by_name.setdefault(
            normalized_fqdn,
            {4: set(), 6: set()},
        )

        if family == "ipv4":
            address = record.get("ip-address")
            require(isinstance(address, str))
            addresses = [address]
        else:
            addresses = record.get("ip-addresses")
            require(isinstance(addresses, list) and len(addresses) >= 1)

        for address in addresses:
            parsed = ipaddress.ip_address(address)
            previous_owner = address_owners.get(address)
            require(previous_owner is None or previous_owner == normalized_fqdn)
            address_owners[address] = normalized_fqdn
            name_records[parsed.version].add(address)

    for normalized_fqdn in sorted(records_by_name):
        name_records = records_by_name[normalized_fqdn]
        for version, record_class in ((4, "A"), (6, "AAAA")):
            ordered_addresses = sorted(
                name_records[version],
                key=lambda value: int(ipaddress.ip_address(value)),
            )
            for address in ordered_addresses:
                if record_class in record_classes:
                    lines.append(
                        f'  local-data: "{normalized_fqdn} IN {record_class} {address}"'
                    )
                if "PTR" in record_classes:
                    lines.append(
                        f'  local-data-ptr: "{address} {normalized_fqdn}"'
                    )

    return (lines, dns_ids)


def _parse_pool(pool: str | None) -> tuple[ipaddress._BaseAddress, ipaddress._BaseAddress] | None:
    """Parse Kea's "start - end" pool notation into address bounds."""
    if not pool:
        return None
    match = POOL_RANGE.fullmatch(pool.strip())
    if match is None:
        return None
    return ipaddress.ip_address(match.group(1)), ipaddress.ip_address(match.group(2))


def _address_in_pool(
    record: dict[str, Any],
    family: str,
    pool_range: tuple[ipaddress._BaseAddress, ipaddress._BaseAddress],
) -> bool:
    """True when this reservation's address falls inside the dynamic pool."""
    raw = (
        record.get("ip-address")
        if family == "ipv4"
        else (record.get("ip-addresses") or [None])[0]
    )
    if raw is None:
        return True
    try:
        address = ipaddress.ip_address(str(raw))
    except ValueError:
        return True
    start, end = pool_range
    return start.version == address.version and start <= address <= end


def insert_reservations(
    config: dict[str, Any],
    family: str,
    source_path: Path,
    has_out_of_pool: bool,
    scope: str | None = None,
    pool_range: tuple[ipaddress._BaseAddress, ipaddress._BaseAddress] | None = None,
) -> tuple[dict[str, Any], list[dict[str, Any]]]:
    if family == "ipv4":
        subnets = config["Dhcp4"]["subnet4"]
        identity_key = "hw-address"
    else:
        subnets = config["Dhcp6"]["subnet6"]
        identity_key = "duid"

    registry = None
    require(isinstance(subnets, list) and len(subnets) == 1)
    existing = subnets[0].get("reservations", [])
    require(isinstance(existing, list))

    resolved: list[dict[str, Any]] = []
    seen_identities: set[str] = set()
    seen_addresses: set[str] = set()
    for record in existing:
        require(isinstance(record, dict))
        if HANDLE_FIELD not in record:
            # Inline public reservation; keep it but still enforce uniqueness.
            identity = record.get(identity_key)
            address = (
                record.get("ip-address")
                if family == "ipv4"
                else (record.get("ip-addresses") or [None])[0]
            )
            if identity is not None and address is not None:
                require(identity not in seen_identities and address not in seen_addresses)
                seen_identities.add(identity)
                seen_addresses.add(str(address))
            resolved.append(record)
            continue

        handle = record.pop(HANDLE_FIELD)
        if scope is not None:
            # FS-970: the access scope is a required
            # reservation fact. A record modelled for a different served scope
            # must never materialize here, or an endpoint reattachment would
            # leave the old and new scopes active together.
            record_scope = record.get("scope")
            require(
                record_scope == scope,
                f"{DIAGNOSTIC}: reservation scope does not match the served scope",
            )
            record.pop("scope", None)
        device_path = source_path / handle
        require(
            device_path.is_file(),
            f"{CROSS_IDENTITY_MISMATCH}: no protected identity file for handle '{handle}'",
        )
        protected = load_device(device_path)
        kind, identity = identity_for_record(family, protected)
        # The IID is a protected identity fragment, not a reservation field; it
        # is carried alongside the record so the join can check it against the
        # reserved address and is stripped again before emission.
        if "iid" in protected:
            record["iid"] = protected["iid"]
        require(identity not in seen_identities)
        seen_identities.add(identity)

        if family == "ipv4":
            address = record.get("ip-address")
            require(isinstance(address, str))
            record[kind] = identity
            require(address not in seen_addresses)
            seen_addresses.add(address)
        else:
            addresses = record.get("ip-addresses")
            require(isinstance(addresses, list) and len(addresses) == 1)
            require(str(addresses[0]) not in seen_addresses)
            seen_addresses.add(str(addresses[0]))
            record[kind] = identity

        # Hostname is a public assignment field only; the registry carries no
        # hostname, so there is no conflict to resolve.
        resolved.append(record)

    # Every reservation must sit inside the served subnet. A fixed address
    # outside it cannot be served by this Kea instance, so emitting it would
    # produce a config that looks valid and reserves an unreachable address. A
    # reservation outside the *pool* is legitimate and is reported through
    # reservations-out-of-pool instead.
    try:
        served = ipaddress.ip_network(str(subnets[0].get("subnet")), strict=False)
    except (ValueError, TypeError):
        served = None
    if family == "ipv6":
        # A stable IID and the reserved address must agree: the IID is the low
        # 64 bits of the address, so a mismatch means the two source fragments
        # disagree about the same identity and one of them is stale.
        for record in resolved:
            iid = record.pop("iid", None)
            if iid is None:
                continue
            raw = (record.get("ip-addresses") or [None])[0]
            if raw is None:
                continue
            compact = str(iid).replace(":", "").replace("-", "").lower()
            require(
                ipaddress.ip_address(str(raw)).exploded.replace(":", "").endswith(compact),
                f"{DIAGNOSTIC}: IPv6 IID does not match the reserved address",
            )

    if served is not None:
        for record in resolved:
            raw = (
                record.get("ip-address")
                if family == "ipv4"
                else (record.get("ip-addresses") or [None])[0]
            )
            if raw is None:
                continue
            address = ipaddress.ip_address(str(raw))
            require(
                address.version == served.version and address in served,
                f"{DIAGNOSTIC}: reservation address is outside the served subnet",
            )

    subnets[0]["reservations"] = resolved
    subnets[0]["reservations-in-subnet"] = True
    # Kea needs both flags to describe the set it is given: a fixed address may
    # sit inside the dynamic pool or outside it, and the two cases are not
    # interchangeable. The caller's `has_out_of_pool` is the previous blanket
    # value; a modeled pool range lets this be decided per reservation.
    if pool_range is not None:
        inside = [
            _address_in_pool(record, family, pool_range) for record in resolved
        ]
        subnets[0]["reservations-in-subnet"] = True
        subnets[0]["reservations-out-of-pool"] = any(not flag for flag in inside)
    else:
        subnets[0]["reservations-out-of-pool"] = has_out_of_pool
    return (config, resolved)


def atomic_write(path: Path, value: dict[str, Any]) -> None:
    path.parent.mkdir(parents=True, exist_ok=True, mode=0o700)
    descriptor, temporary_name = tempfile.mkstemp(prefix=".kea-", dir=path.parent)
    temporary_path = Path(temporary_name)
    try:
        os.fchmod(descriptor, 0o600)
        with os.fdopen(descriptor, "w", encoding="utf-8") as output_handle:
            json.dump(value, output_handle, separators=(",", ":"), sort_keys=True)
            output_handle.write("\n")
            output_handle.flush()
            os.fsync(output_handle.fileno())
        os.replace(temporary_path, path)
    except Exception:
        temporary_path.unlink(missing_ok=True)
        raise


def group_id_from_file(group_name: str, group_file: Path | None = None) -> int:
    """Resolve a local group id from /etc/group without an NSS round trip.

    Containers use `group: files [success=merge] systemd`; calling
    `grp.getgrnam()` at boot can block in the NSS/systemd-userdb path until the
    unit's start timeout (measured on the neon HAT: every gen-kea unit with DNS
    publication timed out at 120s, leaving Unbound and Kea down). The group
    database is a local static file, so read it directly and fail closed with
    the owning diagnostic if the group is absent or malformed.
    """
    path = group_file if group_file is not None else GROUP_FILE
    try:
        lines = path.read_text(encoding="utf-8").splitlines()
    except OSError as exc:
        raise ReservationContractError(
            f"{DIAGNOSTIC}: cannot read local group database {path}: {exc}"
        ) from exc
    for line in lines:
        fields = line.split(":")
        if len(fields) >= 3 and fields[0] == group_name:
            try:
                return int(fields[2])
            except ValueError as exc:
                raise ReservationContractError(
                    f"{DIAGNOSTIC}: invalid gid for group '{group_name}' in {path}"
                ) from exc
    raise ReservationContractError(
        f"{DIAGNOSTIC}: group '{group_name}' is absent from local group database {path}"
    )


def atomic_write_dns(path: Path, lines: list[str], group_name: str) -> None:
    group_id = group_id_from_file(group_name)
    path.parent.mkdir(parents=True, exist_ok=True, mode=0o750)
    os.chmod(path.parent, 0o750)
    os.chown(path.parent, -1, group_id)
    descriptor, temporary_name = tempfile.mkstemp(prefix=".dns-", dir=path.parent)
    temporary_path = Path(temporary_name)
    try:
        os.fchmod(descriptor, 0o640)
        os.fchown(descriptor, -1, group_id)
        with os.fdopen(descriptor, "w", encoding="utf-8") as output_handle:
            output_handle.write("\n".join(lines))
            output_handle.write("\n")
            output_handle.flush()
            os.fsync(output_handle.fileno())
        os.replace(temporary_path, path)
    except Exception:
        temporary_path.unlink(missing_ok=True)
        raise


def parse_args() -> argparse.Namespace:
    parser = argparse.ArgumentParser(add_help=False)
    parser.add_argument("--family", choices=("ipv4", "ipv6"), required=True)
    parser.add_argument("--scope")
    parser.add_argument("--subnet", required=True)
    parser.add_argument("--pool", required=True)
    parser.add_argument("--source", type=Path)
    parser.add_argument("--template", type=Path, required=True)
    parser.add_argument("--output", type=Path, required=True)
    parser.add_argument("--lease-directory", type=Path, required=True)
    parser.add_argument("--dns-output", type=Path)
    parser.add_argument("--dns-namespace")
    parser.add_argument(
        "--dns-record-class", action="append", choices=tuple(sorted(DNS_RECORD_CLASSES))
    )
    parser.add_argument("--dns-group")
    return parser.parse_args()


def main() -> None:
    args = parse_args()
    dns_options = [args.dns_output, args.dns_namespace, args.dns_group]
    dns_enabled = any(value is not None for value in dns_options) or bool(
        args.dns_record_class
    )
    require(
        not dns_enabled
        or (
            args.source is not None
            and all(value is not None for value in dns_options)
            and bool(args.dns_record_class)
        )
    )
    args.lease_directory.mkdir(parents=True, exist_ok=True, mode=0o700)
    with args.template.open("r", encoding="utf-8") as template_handle:
        config = json.load(template_handle)

    joined: list[dict[str, Any]] = []
    if args.source is not None:
        # Fail closed when the protected source is absent. Without this the run
        # silently materializes an empty reservation set, which is
        # indistinguishable from "no endpoint is reserved" -- the exact
        # substitution the SMS forbids.
        require(
            args.source.is_dir(),
            f"{DIAGNOSTIC}: protected reservation source directory is absent",
        )
        config, joined = insert_reservations(
            config,
            args.family,
            args.source,
            False,
            args.scope,
            _parse_pool(args.pool),
        )

    if dns_enabled:
        dns_lines, _ = materialize_dns_lines(
            args.dns_namespace,
            args.dns_record_class,
            args.family,
            joined,
        )
        atomic_write_dns(args.dns_output, dns_lines, args.dns_group)

    atomic_write(args.output, config)


if __name__ == "__main__":
    try:
        main()
    except ReservationContractError as exc:
        msg = exc.args[0] if exc.args and exc.args[0] else DIAGNOSTIC
        print(
            f"{msg}: protected reservation set or Kea template rejected",
            file=sys.stderr,
        )
        raise SystemExit(1)
    except Exception as exc:
        # An unexpected failure is reported as itself. This used to print only the
        # generic DIAGNOSTIC, which made every crash look identical: the neon
        # fixture's `gen-kea-vlan2.service` failed on every boot from 00:55 with
        #   diagnostic.runtime-reservation-secret-record-invalid: protected
        #   reservation set or Kea template rejected
        # and no traceback, so there was nothing to diagnose. A contract violation
        # is still reported as a contract violation; a bug now says what it is.
        import traceback

        traceback.print_exc(file=sys.stderr)
        print(
            f"{DIAGNOSTIC}: protected reservation set or Kea template rejected: "
            f"{type(exc).__name__}: {exc}",
            file=sys.stderr,
        )
        raise SystemExit(1)
