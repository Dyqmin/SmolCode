# Files

The Files and Changes tabs' data (ADR 0112): which files a Session's folder has (git's view, or a walk outside git), the tree
index over them, the fuzzy filter (unused since ADR 0145), reading a file for the viewer (and counting its lines), watching the folder while the panel is open, and
searching the files' text with ripgrep (`ContentSearch`, ADR 0118).
Pure logic, no UI. Read [files](../../../../docs/architecture/files.md) first. Read-only: never writes a file.
