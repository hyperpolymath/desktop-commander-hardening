<!-- SPDX-License-Identifier: CC-BY-SA-4.0 -->
# Security Policy

This is a security tool; reports about the boundary it claims are especially
welcome. In particular: any way for the sandboxed agent to reach Windows files,
drives, interop, backups, credentials or what other WSL distros share; any way
for it to get code run as root when the setup is applied again; any way to
defeat the pin/integrity check; or any claim in the README the scripts do not
actually enforce.

## Reporting a vulnerability

Please report privately, not in a public issue. Use GitHub private
vulnerability reporting for this repository if it is enabled
(Security tab → "Report a vulnerability"). If that route is not available,
contact the maintainer through their GitHub profile and say only that you have
a security report for this repository — do not include exploit details until a
private channel is agreed. No dedicated security email address is published
for this repository; do not send reports to guessed addresses.

Please include: the layer affected (audit / supply chain / isolation /
acceptance), Windows/WSL/Desktop Commander versions, reproduction steps, and
what the agent could reach that it should not.

## Scope and limits

The README's "What this does not cover" section is part of this policy:
network reachability (Windows' localhost and other WSL distros), the hosted
relay account, other AI connectors, the display socket in the first moment
after the sandbox starts, and the shared WSL kernel are known limits, not
vulnerabilities in this kit — unless a report shows the kit claiming otherwise.

## Disclosure

Please allow the maintainer a reasonable chance to fix and re-run the
acceptance test before public disclosure. Credit will be given unless you ask
otherwise.
