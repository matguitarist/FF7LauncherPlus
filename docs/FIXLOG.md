# Fix log

## 2026-12-25 The sidebar slid under the toolbar when a message showed

Symptom: with "Showing the catalog from …" on Browse, the sidebar and the page moved up under the toolbar in a small window. A long message on the Mods page (why a file couldn't be added) pushed the whole sidebar out of sight.
Cause: their texts had `fixedSize(horizontal: false, vertical: true)`. The split view asks its columns for their smallest size at almost no width, and the text answered with one line per letter, so the columns were laid out taller than the window.
Fix: `OfflineBanner` and `ModMessageView` have no `fixedSize`; their texts still wrap. The self-test measures the sidebar at the smallest window size with each of them (`sidebarAtSmallestSize`).
Rule: Don't put `fixedSize(vertical: true)` on wrapping text in a window's columns, outside a scroll view: it becomes the window's smallest height.
