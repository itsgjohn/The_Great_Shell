# Glossary

Words the code, plans and docs use with one fixed meaning. When a name in
the code disagrees with this file, one of them is wrong.

| Term | Meaning |
| --- | --- |
| Overlay | Any surface the shell shows apart from the bar: launcher, notifications, dock, lock screen, wallpaper and so on. |
| Keyboard overlay | An overlay that takes the keyboard while it is open (launcher, clipboard, power menu, overview, prompt, control centre, screenshot, settings). The lock screen takes the keyboard too, but it is not closed by "close every keyboard overlay". |
| Overlay set | The module that owns every overlay's lifetime: showing, surface loss, icon-font lifetime, redraw, the single key-repeat timer and pointer hit-testing. Sources hand it a view; they never touch Wayland handles. |
| Source | Something with file descriptors the event loop polls (Mango socket, D-Bus, PipeWire, timers). A feature with nothing to poll is not a source. |
| Command | A verb a feature answers over IPC (`launcher toggle`, `clipboard copy 3`). Replies are always `ok`, `disabled` or `err usage: ...`. |
| Request | A plain message one source leaves for another ("lock", "copy text", "notify"). Requests go through a fixed-size queue that the request router drains after each loop wake. |
| Request router | The one module that delivers requests between sources. |
| Bar module | One item on the bar (tags, title, clock, tray, ...). It holds its own state, decides whether a new value needs a redraw, and knows its width and how to draw itself. |
| Catalog | The settings catalog: the one place a config key's name, kind and range are written. The `Config` struct holds types and defaults. |
