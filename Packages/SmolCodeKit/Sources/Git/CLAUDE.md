# Git

Reads and changes the git state of a new Session's folder: the current branch (read from files, no process),
the branch list, switching branches and adding worktrees (`git` as a short-lived process). Also lists a folder's
files and their change marks, and what differs from `HEAD` with a file's hunks (`GitChanges.swift`, ADR 0145),
for the Files panel (`RepoFiles.swift`, ADR 0112; see [files](../../../../docs/architecture/files.md)). Asks GitHub
about pull requests (`GitHubClient.swift`, `PullRequestStatus.swift`, ADR 0177): one GraphQL request with `gh`'s
token (`GhAuth`, tokens in memory only), and a folder's `origin` read from its config file; see
[read-model](../../../../docs/architecture/read-model.md), "Pull requests". Read
[workspaces](../../../../docs/architecture/workspaces.md) ("A new Session's branch and model").
