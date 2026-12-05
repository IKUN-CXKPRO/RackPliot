# Third-Party Notices

RackPilot currently ships **no third-party source code or binary dependencies**.

## Apple platform frameworks (system-provided, not redistributed)

| Framework | Usage | License |
| --- | --- | --- |
| SwiftUI | User interface | Apple SDK terms (system framework) |
| AppKit | Window management, panels | Apple SDK terms |
| Foundation / URLSession | Networking, JSON | Apple SDK terms |
| Security | Keychain, certificate handling | Apple SDK terms |
| CryptoKit | SHA-256 certificate fingerprints | Apple SDK terms |
| WebKit | HTML5 Virtual Console | Apple SDK terms |
| Charts | Power / temperature history | Apple SDK terms |
| Network | Future IPMI / Telnet transports | Apple SDK terms |

System frameworks are linked at build time and are not redistributed as part of this repository.

## Protocols and specifications referenced (no code copied)

- DMTF Redfish Specification 1.4.0 and Redfish Resource Schemas.
- DMTF Web Services Management (WS-Management) and WS-Enumeration.
- Dell DCIM CIM schema (class names and URIs only, used for interoperability).
- IPMI v2.0 specification (planned).

## Interoperability statement

RackPilot analyzes iDRAC7 behavior (HTTP requests, Redfish resources, WS-Man classes) solely to achieve
interoperability. No Dell proprietary source code, firmware, JavaScript or other copyrighted assets are
redistributed in this repository.

If a third-party dependency is added in the future, it must use a permissive license
(Apache-2.0, MIT, BSD-2-Clause, BSD-3-Clause, ISC, Zlib) and be recorded in this file together with its
license text and attribution requirements.
