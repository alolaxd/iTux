#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-2.0-or-later
"""clean-registry.py IN OUT: copy a Wine registry file without anything that describes the machine it was made on."""
import re, sys
src, dst = sys.argv[1:3]
DROP = re.compile(r'^"(MachineGuid|ProductId|DigitalProductId|InstallDate|InstallTime|Hostname|NV Hostname|Domain|NV Domain|SearchList|NameServer|DhcpNameServer|DhcpDomain|HwProfileGuid|TimeZoneKeyName|StandardName|DaylightName|StandardStart|DaylightStart|StandardBias|DaylightBias|Bias|ActiveTimeBias|DynamicDaylightTimeDisabled|LocaleName|Nation|sCountry|SerialNumber)"=', re.I)
SET = {'computername': '"ComputerName"="ITUX"', 'registeredowner': '"RegisteredOwner"="player"', 'registeredorganization': '"RegisteredOrganization"=""'}
# Names that also belong to static tables (the list of all time zones, locale tables) are kept there.
STATIC = re.compile(r'\\\\(Time Zones|Nls|Locale)\\\\|\\\\Time Zones', re.I)
SECTIONS = re.compile(r'^\[(Control Panel\\\\International|.*\\\\TimeZoneInformation|.*\\\\Enum\\\\|.*\\\\Control\\\\DeviceClasses|.*\\\\NetworkCards|.*Tcpip\\\\Parameters\\\\Interfaces|.*\\\\MountedDevices|.*\\\\Print\\\\Printers\\\\|Volatile Environment)', re.I)
out, skip, section, cont = [], False, '', False
for line in open(src, encoding='latin-1', newline='\n').read().split('\n'):
    if cont:                                   # continuation of a dropped multi-line value
        cont = line.endswith('\\')
        continue
    if line.startswith('['):
        section, skip = line, bool(SECTIONS.match(line))
        line = re.sub(r'\] \d+$', '] 0', line)  # when the key was made
    if skip:
        continue
    if line.startswith('#time='):
        line = '#time=0'
    if DROP.match(line) and not STATIC.search(section):
        cont = line.endswith('\\')
        continue
    m = re.match(r'"([^"]+)"=', line)
    if m and m.group(1).lower() in SET:
        line = SET[m.group(1).lower()]
    out.append(line)
open(dst, 'w', encoding='latin-1', newline='\n').write('\n'.join(out))
