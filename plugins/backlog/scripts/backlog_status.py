"""The write of ONE native issue status, after its intent line is journaled. Stdlib only, spawns nothing.

`backlog_apply.execute_status` builds the write classes (the only place that builds them) and journals the
`intent`; this module runs the steps with what it is handed: the label change (labels first), the status write
(`StatusGh`), a follow-up read that must show the requested name (`Gh.fetch_native_status`), and, when the status
step fails after a label change, the reverse label change. The outcome is journaled `applied`, `failed`,
`partial` or `rolled-back`, never any issue text.
"""

from __future__ import annotations

from backlog_common import printable
from backlog_gh import PartialApplyError


def _failure(tag, journal, edit, exc, apply_gh, uncertain=False) -> int:
    """The status write (or its check) failed. Undo the label change of this call when there was one.

    `uncertain` is set when the write itself succeeded and only the follow-up read failed or disagreed: the status
    may have been written, only the labels are put back, so the outcome is `partial`, never `failed` or `rolled-back`.
    """
    issue = edit.issue
    state = "partial" if uncertain else None
    note = " (uncertain state: the status may have been written)" if uncertain else ""
    if apply_gh is None:
        journal.append({"issue": issue, "status": state or "failed", "kind": "status"})
        print("[%s] error: #%d: %s%s" % (tag, issue, printable(exc), note))
        return 1
    try:
        apply_gh.edit_labels(issue, edit.remove, edit.add)
    except RuntimeError as undo_exc:
        journal.append({"issue": issue, "status": "partial", "kind": "status"})
        print("[%s] error: #%d: %s%s (the label change could not be undone: %s)" % (
            tag, issue, printable(exc), note, printable(undo_exc)))
        return 1
    journal.append({"issue": issue, "status": state or "rolled-back", "kind": "status"})
    print("[%s] error: #%d: %s%s (the label change was undone)" % (tag, issue, printable(exc), note))
    return 1


def write_status(tag, journal, edit, status, status_before, apply_gh, status_gh, reader) -> int:
    """`apply_gh` is None when the call changes no label; `reader` is a read-only `Gh`."""
    try:
        if apply_gh is not None:
            try:
                apply_gh.edit_labels(edit.issue, edit.add, edit.remove)
            except PartialApplyError as exc:
                journal.append({"issue": edit.issue, "status": "partial", "kind": "status"})
                print("[%s] error: #%d: %s" % (tag, edit.issue, printable(exc)))
                return 1
            except RuntimeError as exc:
                journal.append({"issue": edit.issue, "status": "failed", "kind": "status"})
                print("[%s] error: #%d: %s" % (tag, edit.issue, printable(exc)))
                return 1
        try:
            status_gh.set_status(edit.issue, status)
        except RuntimeError as exc:
            return _failure(tag, journal, edit, exc, apply_gh)
        try:
            seen = reader.fetch_native_status(edit.issue)
            if seen != status:
                raise RuntimeError("the status of #%d reads %r after the write, not %r" % (edit.issue, seen, status))
        except RuntimeError as exc:
            return _failure(tag, journal, edit, exc, apply_gh, uncertain=True)
        journal.append({"issue": edit.issue, "status": "applied", "kind": "status"})
    except OSError as exc:
        print("[%s] error: #%d: the journal could not record the outcome (%s)" % (tag, edit.issue, printable(exc)))
        return 1
    print("[%s] applied: status %s -> %s added=%s removed=%s journal=%s" % (
        tag, status_before or "none", status, ",".join(edit.add) or "-", ",".join(edit.remove) or "-",
        printable(journal.path)))
    return 0
