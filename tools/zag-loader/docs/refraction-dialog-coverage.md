# Refraction dialog coverage

Reuses the existing dialog chrome, header, field, seal button, cancel link and hand cursor. All previously identified app-owned NSAlert, alert and confirmationDialog sites now use shared Refraction content. Native file panels and OS-controlled security prompts remain native; external Sparkle update UI is unchanged. Native menus are unchanged. Checksum entry requires the same independently supplied 64-character SHA-256; Continue is disabled until valid and the original caller validation remains. Sensitive export and analytics consent do not default to affirmative keyboard action. 

Converted: checksum, USB pairing/import/export confirmation and result, installed-app and multi-device refresh, diagnostic export error, activity clearing, privacy settings and launch consent, development update messages and About. No change to signing, trust or checksum verification policy. Automatic modern pairing handoff is not implemented in this change.

Source-only implementation: macOS compile, modal presentation, focus, keyboard, cursor, dark/light and all call-site testing required.
