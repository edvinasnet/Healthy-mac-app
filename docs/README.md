# HealthyMac documentation

How HealthyMac works internally.

| Document | Covers |
|---|---|
| [architecture.md](architecture.md) | Overall structure, threading, data flow, source layout |
| [uninstaller.md](uninstaller.md) | Finding apps, matching leftover files, orphan detection, removal |
| [disk-scan.md](disk-scan.md) | Full file system scan: generated folders and caches, large files, size explorer |
| [optimize.md](optimize.md) | Maintenance jobs: what each one runs, which need root, how they share one admin prompt |
| [status.md](status.md) | Live system overview: health score, CPU, GPU, memory, battery, disk, network, top apps |
| [processes.md](processes.md) | Process scanning, categorisation, ports and folders, killing, Docker |
| [privileges-and-safety.md](privileges-and-safety.md) | Why there is no helper tool, the admin prompt, the safety guard, macOS permissions |
| [development.md](development.md) | Building, the icon generator, debugging tips, extending the app |
