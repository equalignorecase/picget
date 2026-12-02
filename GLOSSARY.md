# Picget

Picget is a native macOS desktop widget application built around lightweight, offline-first panels that sit on the user's desktop.

## Language

**Widget**:
A single floating desktop item with its own position, size, appearance, and content.
_Avoid_: Panel, Tile, Card

**Widget Kind**:
The category of content a Widget presents: Image, Slideshow, Clock, Countdown, or Sticky Note.
_Avoid_: Widget Type, Module, Plugin

**Widget Frame**:
The shared outer shell common to every Widget, governing geometry, corner curvature, opacity, backdrop, position locking, and click-through behavior.
_Avoid_: Window, Container, Chrome

**Backdrop**:
The visual surface behind non-full-bleed Widget content—either clear (frameless transparent), translucent glass, solid color, or an imported image.
_Avoid_: Background Layer, Fill, Wallpaper

**Asset**:
An imported, immutable local media file (PNG, JPEG, or GIF) stored inside Picget's library and referenced by one or more Widgets.
_Avoid_: Image File, Media, Attachment

**Edit Desktop Mode**:
A global mode that lifts all Widgets above normal windows and temporarily overrides lock and click-through so any Widget can be moved, resized, or recovered.
_Avoid_: Edit Mode, Unlock All

**Low Power Mode**:
A power-saving state (manual or following macOS) that reduces animation rates, pauses automatic slideshow rotation, and slows clock updates to minute granularity.
_Avoid_: Battery Saver, Eco Mode

### Widget Kinds

**Image Widget**:
A Widget displaying a single static image or animated GIF Asset.
_Avoid_: Photo Frame, Picture

**Slideshow**:
A Widget that cycles through an ordered or shuffled list of imported Assets on a schedule or on manual advance.
_Avoid_: Album, Gallery, Carousel

**Clock**:
A Widget showing current time and optional date in digital or analog form for a chosen time zone.
_Avoid_: Watch, Time Widget

**Countdown**:
A Widget tracking remaining (or elapsed) time relative to a named target event date.
_Avoid_: Timer, Event Counter

**Sticky Note**:
A Widget displaying either freeform text or an interactive list of Checklist Items.
_Avoid_: Memo, To-Do Widget

**Checklist Item**:
A single toggleable task line with text and a completed state inside a Sticky Note.
_Avoid_: Todo, Bullet, Task Row
