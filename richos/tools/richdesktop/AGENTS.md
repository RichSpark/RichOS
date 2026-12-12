# Before working on RichDesktop

Read [How RichDesktop works](README.md) before diagnosing a recording, changing behavior or planning a test. Follow the links for the feature in question. Check the current implementation and the earlier regression evidence before drawing a conclusion. When a recording begins mid-session, distinguish what it shows from what you infer about earlier actions.

A one-point edge is intentional while an icon represents a live window. Check the owner process, launch time, window number, tile and current view. Quitting RichDesktop and quitting the window's app require different outcomes. Read the restart table and run the corresponding positive and negative cases. Never treat a screen coordinate or a Dock dot as proof of ownership.

Read [verification and retries](../../../docs/development/verification-retries.md) before testing. Run app interactions only in the [signed test VM](../../../docs/testvm.md). Use synthetic guest accounts. Keep recordings, user data and private evidence out of the public repository.

When behavior changes, update the guide, the owning automated checks and the relevant VM scenario together. Include the previous behavior, the new result and what must remain unchanged in the handoff. Call out untested cases.
