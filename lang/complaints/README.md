# Stebe Language Complaint Box

When building a real full app in Stebe, append a concrete complaint whenever the language or compiler gets in your way, forces an ugly workaround or fake UI, misses a real iOS/app primitive, gives a bad error, or lets invalid code slip past `check` into `swiftc`.

Each complaint file (`lang/complaints/<app>.md`) records:
- **What I was trying to build** (the real app screen, flow, or interaction)
- **What happened / what blocked me** (exact compiler error or missing capability)
- **Workaround used (or why it was impossible)**
- **Smallest orthogonal language primitive or compiler fix that would solve it cleanly** (avoid kitchen-sink requests)
