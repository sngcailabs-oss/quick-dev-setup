# Governance

This document says who decides what in Quick Dev Setup, and how. It is deliberately
short. If a rule here gets in the way of doing the right thing, change the rule —
see [Changing this document](#changing-this-document).

## Who is who

- **Users** run the tool. Their bug reports and questions are the main input.
- **Contributors** open issues, review, and send pull requests. Anyone can be one.
- **Maintainers** have merge access, cut releases, and handle security and conduct
  reports. They are listed in [MAINTAINERS.md](MAINTAINERS.md).
- **Organisation owners** administer the
  [sngcailabs-oss](https://github.com/sngcailabs-oss) organisation: repository
  settings, access, billing. They do not overrule a technical decision made by the
  maintainers, and they are the escalation path if the maintainers cannot resolve
  something among themselves.

## How decisions are made

The default is **lazy consensus**: a proposal stands unless someone raises a
substantive objection, and silence is agreement.

### Routine changes

A bug fix, a catalog correction, a documentation edit, a new test. One maintainer
approval plus green CI is enough. The author may merge their own pull request once
it is approved. Reviewers should respond within about a week; if nobody does, ask
again in the pull request rather than merging unreviewed behaviour changes.

### Significant changes

A new phase, a new platform, a new installer type, a change to the CLI surface, the
state file or catalog schema, a new runtime dependency, or anything that changes what
the tool does to a user's machine. For these:

1. Open an issue first and describe the problem, the proposed change, and the
   alternatives you considered. A pull request may follow, but the issue is where
   the decision is recorded.
2. Leave the issue open for comment for at least **7 days**.
3. Merge when at least **two maintainers** approve and no substantive objection is
   open. If the project has fewer than two active maintainers, one approval is
   enough.
4. Link the issue from the pull request and note the decision in the changelog if
   users will notice it.

An objection must be technical and actionable — a concrete failure mode, a
compatibility break, a security risk, a maintenance cost. "I don't like it" is not
an objection; "this breaks bash 3.2 on macOS" is.

### When consensus fails

Maintainers vote in the issue: one vote each, majority wins, and the
longest-serving maintainer breaks a tie. The vote and its reasoning stay in the
issue. Organisation owners are asked to decide only if the maintainers are evenly
split and the tie-break is contested.

### Security and conduct

Security reports are handled privately under [SECURITY.md](SECURITY.md) and are not
discussed in public until a fix is available. Conduct reports are handled under
[CODE_OF_CONDUCT.md](CODE_OF_CONDUCT.md); a maintainer named in a report takes no
part in handling it.

## Becoming a maintainer

- Any maintainer may nominate a contributor.
- The usual bar: a sustained record of merged contributions (roughly three or more
  pull requests, or equivalent triage, testing or documentation work), sound
  judgement in review, and agreement to the Code of Conduct.
- Existing maintainers decide by lazy consensus; if nobody objects within 7 days the
  person is added to [MAINTAINERS.md](MAINTAINERS.md) and given merge access.
- Access is granted through the organisation, not through personal repositories.

## Stepping down

A maintainer may step down at any time by saying so in an issue or to another
maintainer; access is removed and they are listed as emeritus. Maintainers inactive
for six months or more may be moved to emeritus after a check-in. Emeritus
maintainers can return to active status on request, no re-nomination needed.

## Releases

Any maintainer may cut a release, following the checklist in
[CONTRIBUTING.md](CONTRIBUTING.md). Releases are annotated tags on `main`, with the
changelog entry written first. There is no fixed cadence: releases happen when there
is something worth releasing. The plan for what comes next lives in
[ROADMAP.md](ROADMAP.md).

## Changing this document

Open a pull request against this file, leave it open for at least 7 days, and merge
it with the approval of two maintainers (or all active maintainers if there are
fewer than two). The same rules apply to [MAINTAINERS.md](MAINTAINERS.md) and
[ROADMAP.md](ROADMAP.md).
