# setIME

Select IME by hotkeys.

![Icon](./setime/Assets.xcassets/AppIcon.appiconset/setime-256.png)

## Share shortcuts between Macs

1. Assign shortcuts on the first Mac. Open Settings and choose **Export…** to save a JSON file in a synced folder.
2. On **each** Mac, including the first, select **Choose shared file…** and open that file. Export alone only saves a copy.
3. setIME reloads the shared file at launch and when it returns to the foreground. Use **Reload** to refresh it manually. Your sync provider handles delivery between Macs.

**Use local file** returns to the previous local configuration. For a one-time transfer, **Import…** merges shortcuts into the active file and updates the modifier-only delay. Matching IDs are replaced. Other IDs are preserved. Duplicate assignments are rejected before saving.

Shortcut files use macOS input source IDs. Only installed, enabled sources appear in the list. An unassigned source has no entry. An empty key code means modifiers only. For example,

```json
{
  "version": 2,
  "shortcuts": {
    "com.apple.keylayout.ABC": {
      "modifiers": ["command", "shift"],
      "key_code": "c"
    }
  },
  "modifier_only_delay": 0.12
}
```

The file contains no input source order. Each Mac uses its own menu or its own manual order. Login options and the system shortcut for selecting the next input source also stay local. Older configurations are not migrated.
