# Non-Activating Desktop Interaction for All Widget Kinds

Desktop panels sit at `CGWindowLevelForKey(.desktopWindow) + 1` with `canBecomeKey = false` so they never steal keyboard focus from foreground applications. Rather than making Sticky Notes key-capable desktop text editors, we allow lightweight non-activating clicks on desktop widgets (toggling checklist items, advancing slideshow images) while routing text editing and configuration to the Management window (opened on double-click). This preserves predictable macOS focus behavior and avoids fighting desktop window levels during typing.
