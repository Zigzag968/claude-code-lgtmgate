"""`backlog_cli.py set`: change the axis labels of ONE issue, dry run first. Stdlib only.

A light, single-issue counterpart of the catch-up tooling. Each axis flag REPLACES the labels of its axis on the
issue (`--status needs-info` removes the live `status:*` label and adds `status:needs-info`). The change is
validated with the triage rules (`backlog_triage.validate`: protected labels, owned axes, unknown labels, the lint
of the resulting state, a stale read), then printed. Without `--apply` nothing is written.

`--blocked-by M` / `--unblock M` (repeatable, alone or with axis flags) add or remove GitHub native dependencies of
the issue, REST only (`backlog_gh.DepGh`, reached through `backlog_apply.execute_deps`). A link already in the live
`blockedBy` (or an unblock of one that is not there) is a noop. Same apply conditions and same journal.

`--apply` writes only when: the mode is `write-supervised` or `free`, `repo:` is set, the fresh live read
validates, and the journal line of the intent could be written BEFORE the write (`backlog_apply.execute_set`).
There is no snapshot and no digest for a single issue.

Promotion: adding `status:ready` or an agent executor is refused unless the repo opted in with
`promotion: checked` AND the deterministic check of `backlog_promote.py` passes on the fresh read. A dependency
added by `--blocked-by` in the same call counts as a blocker: an open one refuses the promotion before any write.
The executor flag `nightly` is never set by this command.

With `status_source: native`, `--status ready` and `--status inbox` write the native issue status (Todo, Backlog)
instead of a label: every live `status:*` label is removed, then ONE status write goes through
`backlog_apply.execute_status`, which checks it with a follow-up read and undoes the label change when it fails.
`--status ready` is always a promotion. A closed issue is refused before any write (a status write can reopen it).
`--status needs-info` and the other axes stay labels.

This module never builds the write chokepoint itself and spawns nothing: the write goes through
`backlog_apply.execute_set`. A capped axis (`priority` by default) needs a real open-issue count, fetched only
when the change adds a capped label. There is no way to name a raw label.
"""

from __future__ import annotations

import argparse
import json
from typing import List, Optional, Tuple

from backlog_apply import RefusedError, execute_deps, execute_set, execute_status, stage_one
from backlog_common import LabelEdit, is_open, label_names, positive_int, printable, repo_assertion_error
from backlog_gh import MAX_DEP_LINKS
from backlog_lint import lint
from backlog_promote import check_promotion, effective_promotion, reserved_adds, wants_promotion
from backlog_triage import OPEN_LIMIT, Proposal, validate

TAG = "set"
AXIS_FLAGS = ("status", "type", "size", "exec", "priority", "area")
MAX_REASON = 200


_positive_int = positive_int


def build_parser(cfg=None) -> argparse.ArgumentParser:
    parser = argparse.ArgumentParser(
        prog="backlog_cli.py set",
        allow_abbrev=False,
        description="Change the axis labels of ONE issue (dry run unless --apply). Each axis flag replaces the labels "
        "of its axis. Needs mode write-supervised or free and `repo:` to write.",
    )
    parser.add_argument("--issue", type=_positive_int, required=True, help="issue number")
    for axis in AXIS_FLAGS:
        if cfg is None:
            choices = None
        elif axis == "area" and not cfg.labels.get("area"):
            choices = None  # a free area axis (the default: no fixed values) accepts any value
        else:
            choices = list(cfg.labels.get(axis, ()))
        parser.add_argument("--" + axis, choices=choices, metavar="VALUE", help="set the %s axis to this value" % axis)
    parser.add_argument("--blocked-by", type=_positive_int, action="append", default=[], metavar="N",
                        help="add a native 'blocked by' dependency on this issue number (repeatable)")
    parser.add_argument("--unblock", type=_positive_int, action="append", default=[], metavar="N",
                        help="remove a native 'blocked by' dependency on this issue number (repeatable)")
    parser.add_argument("--reason", default="", help="why (journal only, cut to %d characters)" % MAX_REASON)
    parser.add_argument("--repo", help="OWNER/NAME: an assertion that must match `repo:` of the config, never a selector")
    parser.add_argument("--apply", action="store_true", help="write to GitHub (otherwise a dry run)")
    return parser


def _requested(args) -> List[Tuple[str, str]]:
    return [(axis, "%s:%s" % (axis, getattr(args, axis))) for axis in AXIS_FLAGS if getattr(args, axis) is not None]


def _plan_line(issue: int, requested, before, after, promoting: bool) -> str:
    added = ["+" + n for n in sorted(after - before)]
    removed = ["-" + n for n in sorted(before - after)]
    changes = " ".join(added + removed)
    if promoting:
        return "[%s] #%d promotion requested (%s)" % (TAG, issue, changes)
    parts = []
    for axis, _ in requested:
        prefix = axis + ":"
        old = ",".join(sorted(n for n in before if n.startswith(prefix))) or "(none)"
        new = ",".join(sorted(n for n in after if n.startswith(prefix))) or "(none)"
        parts.append("%s -> %s" % (old, new))
    return "[%s] #%d %s (%s)" % (TAG, issue, "; ".join(parts), changes)


def _live_blockers(issue: dict) -> set:
    nodes = (issue.get("blockedBy") or {}).get("nodes") or []
    return {int(node["number"]) for node in nodes if isinstance(node, dict) and str(node.get("number", "")).isdigit()}


def _refuse(text: str) -> int:
    print("[%s] refused: %s" % (TAG, text))
    return 1


def _check_args(args, parser, requested, dep_add, dep_remove, cfg) -> Optional[int]:
    if not requested and not dep_add and not dep_remove:
        parser.error("give at least one of --status, --type, --size, --exec, --priority, --area, --blocked-by, --unblock")
    if args.issue in dep_add or args.issue in dep_remove:
        return _refuse("an issue cannot block itself (#%d)" % args.issue)
    if set(dep_add) & set(dep_remove):
        return _refuse("--blocked-by and --unblock name the same issue: %s" % ", ".join(
            "#%d" % n for n in sorted(set(dep_add) & set(dep_remove))))
    if len(dep_add) + len(dep_remove) > MAX_DEP_LINKS:
        return _refuse("too many dependency changes (max %d per call)" % MAX_DEP_LINKS)
    error = repo_assertion_error(cfg, args.repo)
    if error:
        return _refuse(error)
    return None


def _dep_changes(args, issue: dict, dep_add: List[int], dep_remove: List[int]) -> Tuple[List[int], List[int]]:
    live_blockers = _live_blockers(issue)
    add_links = [n for n in dep_add if n not in live_blockers]
    remove_links = [n for n in dep_remove if n in live_blockers]
    for number in dep_add:
        if number in live_blockers:
            print("[%s] #%d blocked-by #%d noop (already blocked)" % (TAG, args.issue, number))
    for number in dep_remove:
        if number not in live_blockers:
            print("[%s] #%d unblock #%d noop (not blocked by it)" % (TAG, args.issue, number))
    return add_links, remove_links


def _native_role(args, cfg) -> Optional[str]:
    """`intake` or `ready` when `--status` names a role the native status replaces (`status_source: native`)."""
    if cfg.status_source != "native" or args.status is None:
        return None
    for role in ("intake", "ready"):
        if cfg.role_label(role) == "status:" + args.status:
            return role
    return None


def _target_labels(issue: dict, requested, native: bool = False) -> Tuple[frozenset, frozenset]:
    before = frozenset(label_names(issue))
    after = set(before)
    if native:  # the native status replaces the whole `status:*` axis: no status label stays
        after = {name for name in after if not name.startswith("status:")}
        requested = [(axis, label) for axis, label in requested if axis != "status"]
    for axis, label in requested:
        prefix = axis + ":"
        after = {name for name in after if not name.startswith(prefix)}
        after.add(label)
    return before, frozenset(after)


def _check_labels(args, cfg, gh, issue, live_labels, requested, before, after, reason, add_links=(), native_ready=False):
    """Validate the label change; returns (exit code or None to go on, promotion verdict or None)."""
    added_capped = sorted((after - before) & set(cfg.caps))
    open_issues: List[dict] = []
    if added_capped:
        try:
            open_issues = gh.fetch_issues("open", OPEN_LIMIT)
        except (RuntimeError, ValueError, KeyError, TypeError, OSError, json.JSONDecodeError) as exc:
            print("[%s] error: %s" % (TAG, printable(exc)))
            return 1, None

    codes: List[str] = []
    if after != before:  # `validate` answers `noop` for an unchanged set: a native ready may change no label
        results = validate([Proposal(args.issue, before, after, reason, "high")], [issue], live_labels, cfg)
        codes = list(results[0].codes)
    if native_ready:  # the issue would read Todo: lint it as ready (an Executor, a size), as the label path does
        ready_issue = {"number": args.issue, "state": "OPEN", "labels": sorted(after), "nativeStatus": cfg.roles["ready"]}
        codes = list(dict.fromkeys(codes + ["lint:" + v.code for v in lint([ready_issue], cfg, caps={})]))
    for label in added_capped:
        total = sum(1 for i in open_issues if is_open(i) and label in label_names(i)) + 1
        if total > cfg.caps[label]:
            codes.append("cap-exceeded:%s" % label)
    promoting = native_ready or effective_promotion(before, after, cfg)
    print(_plan_line(args.issue, requested, before, after, promoting))
    if codes:
        return _refuse("rejected: %s" % ",".join(codes)), None
    if not promoting:
        return None, None
    verdict = check_promotion(issue, after, cfg)
    facts = verdict.facts
    print("[%s] promotion: checkboxes=%d size=%s type=%s blockers=%d verdict=%s" % (
        TAG, facts["checkboxes"], printable(facts["size"]) or "-", printable(facts["type"]) or "-",
        facts["blockers"], "ok" if verdict.ok else "refused"))
    if not verdict.ok:
        return _refuse("promotion: %s" % ",".join(printable(code) for code in verdict.codes)), None
    for number in add_links:
        try:
            blocker = gh.fetch_issue(number)
        except (RuntimeError, ValueError, KeyError, TypeError, OSError, json.JSONDecodeError) as exc:
            print("[%s] error: %s" % (TAG, printable(exc)))
            return 1, None
        if is_open(blocker):
            return _refuse("promotion: open-blocker:%d" % number), None
    return None, verdict


def _write(args, cfg, apply_runner, before, after, reason, verdict, labels_change, deps_change, add_links, remove_links,
           status_change=None) -> int:
    if status_change or labels_change:
        edit = LabelEdit(
            issue=args.issue,
            before=tuple(sorted(before)),
            after=tuple(sorted(after)),
            add=tuple(sorted(after - before)),
            remove=tuple(sorted(before - after)),
            reason=reason,
        )
        if status_change:
            rc = execute_status(cfg, edit, status_change[1], status_change[0], reason, verdict, apply_runner=apply_runner)
        else:
            rc = execute_set(cfg, edit, reason, verdict, apply_runner=apply_runner)
        if rc != 0 or not deps_change:
            return rc
    return execute_deps(cfg, args.issue, add_links, remove_links, reason, dep_runner=apply_runner)


def main(argv: List[str], cfg, gh=None, apply_runner=None) -> int:
    parser = build_parser(cfg)
    args = parser.parse_args(argv)
    requested = _requested(args)
    dep_add = sorted(set(args.blocked_by))
    dep_remove = sorted(set(args.unblock))
    refused = _check_args(args, parser, requested, dep_add, dep_remove, cfg)
    if refused is not None:
        return refused

    # A promotion (ready / an agent executor) is decided from the arguments, BEFORE any read: a repo that did not
    # opt in with `promotion: checked` never reaches gh for it.
    wants = wants_promotion((label for _, label in requested), cfg)
    if wants and cfg.promotion != "checked":
        return _refuse(
            "promotion-off: adding %s stays a human triage decision (set `promotion: checked` in .claude/backlog.yml)"
            % ", ".join(sorted(label for _, label in requested if label in reserved_adds(cfg)))
        )
    if args.apply:
        try:
            stage_one(cfg, True)  # mode, repo, --apply: checked before any live read
        except RefusedError as exc:
            return _refuse(printable(exc))

    if gh is None:
        from backlog_gh import Gh

        gh = Gh(cfg)
    try:
        issue = gh.fetch_issue(args.issue, with_body=wants)
        live_labels = gh.fetch_label_names()
    except (RuntimeError, ValueError, KeyError, TypeError, OSError, json.JSONDecodeError) as exc:
        print("[%s] error: %s" % (TAG, printable(exc)))
        return 1
    if not is_open(issue):
        return _refuse("rejected: issue-not-open")

    native_role = _native_role(args, cfg)
    native_before, status_change = None, None
    if native_role:
        try:
            native_before = gh.fetch_native_status(args.issue)
        except (RuntimeError, ValueError, KeyError, TypeError, OSError, json.JSONDecodeError) as exc:
            print("[%s] error: %s" % (TAG, printable(exc)))
            return 1
        if native_before != cfg.roles[native_role]:
            status_change = (native_before, cfg.roles[native_role])

    add_links, remove_links = _dep_changes(args, issue, dep_add, dep_remove)
    deps_change = bool(add_links or remove_links)
    before, after = _target_labels(issue, requested, native=bool(native_role))
    labels_change = after != before
    if not labels_change and not deps_change and not status_change:
        print("[%s] #%d noop (already in the target state)" % (TAG, args.issue))
        return 0

    reason = printable(args.reason).strip()[:MAX_REASON] or "set"
    verdict = None
    if labels_change or native_role == "ready":
        rc, verdict = _check_labels(args, cfg, gh, issue, live_labels, requested, before, after, reason,
                                   add_links, native_ready=native_role == "ready")
        if rc is not None:
            return rc
    if status_change:
        print("[%s] #%d native status %s -> %s" % (TAG, args.issue, (printable(status_change[0]) if status_change[0] else "none"), status_change[1]))
    for number in add_links:
        print("[%s] #%d planned blocked-by: +#%d" % (TAG, args.issue, number))
    for number in remove_links:
        print("[%s] #%d planned blocked-by: -#%d" % (TAG, args.issue, number))
    if not args.apply:
        print("[%s] dry-run only: nothing was written (add --apply)" % TAG)
        return 0
    return _write(args, cfg, apply_runner, before, after, reason, verdict, labels_change, deps_change,
                  add_links, remove_links, status_change)
