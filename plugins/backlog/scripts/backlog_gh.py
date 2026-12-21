"""The `gh` chokepoint of the backlog plugin. Stdlib only.

Four classes, and this is the only module of the plugin that spawns a process:

* `Gh` (reads + ONE write, `issue create`). With `status_source: native` it also reads two fixed REST paths
  (`planning-statuses` and the open issues) through `gh api`, GET only. Its guarantees, all enforced before any
  process is spawned:
  - mode `off` (which is also what a missing or invalid `.claude/backlog.yml` resolves to) reaches nothing;
  - only allow-listed verb pairs run: four reads and ONE write. Every other verb raises `ModeError`;
  - the argv is built here: only the flags of each verb's allow-list pass, so a caller can never smuggle a
    repo override, a browser/editor flag or an assignment flag; the configured `repo` is injected as `-R`;
  - a write needs the mode to permit it (`propose` never writes, `write-supervised` needs `confirmed=True`,
    `free` writes) and is counted against a per-instance write cap; total calls are capped too.
* `ApplyGh`, the label-write half used by the catch-up and label-sync tooling. It is a SIBLING of `Gh`, never a
  subclass, and `Gh.WRITE_ALLOW` stays exactly `{("issue", "create")}`. It runs three verbs only (`issue edit`
  with `--add-label` / `--remove-label`, `label create` with `--color` / `--description`, `label edit` with
  `--color` only), needs an `ApplyGrant` that only `backlog_apply.py` mints after every apply condition has
  passed, injects `-R <repo>` itself, validates every issue number and label name, and is capped per instance.
  It has no delete or rename verb (`label edit` carries no name flag) and no read method.
* `DepGh`, the dependency-write half ("Blocked by", REST only, never GraphQL). A third SIBLING, never a subclass
  of `Gh` or `ApplyGh`: `Gh.WRITE_ALLOW` and `APPLY_ALLOW` stay unchanged. It refuses to build unless the mode is
  `write-supervised` or `free` and `repo` is set, builds three `gh api` shapes only (resolve an issue id, POST a
  blocked_by link, DELETE one) from validated integers and the validated `OWNER/NAME` of the config, and is
  capped per instance.
* `StatusGh`, the native-status write (`status_source: native` only). A fourth SIBLING, never a subclass of the
  others; the allow-lists stay unchanged. One REST shape only (`gh api -X PATCH repos/OWNER/NAME/issues/N -f
  status=NAME`), two allowed names (the configured intake and ready statuses), one call per instance, response
  never read. The check of the write is a GET through `Gh.fetch_native_status`.
"""

from __future__ import annotations

import json
import re
import subprocess
from dataclasses import dataclass
from typing import Any, Callable, Dict, FrozenSet, List, Optional, Sequence, Tuple

READ_ALLOW: FrozenSet[Tuple[str, str]] = frozenset(
    {("issue", "list"), ("issue", "view"), ("pr", "list"), ("label", "list")}
)
WRITE_ALLOW: FrozenSet[Tuple[str, str]] = frozenset({("issue", "create")})

ALLOWED_FLAGS: Dict[Tuple[str, str], FrozenSet[str]] = {
    ("issue", "list"): frozenset({"--state", "--limit", "--json"}),
    ("issue", "view"): frozenset({"--json"}),
    ("pr", "list"): frozenset({"--state", "--limit", "--json"}),
    ("label", "list"): frozenset({"--limit", "--json"}),
    ("issue", "create"): frozenset({"--title", "--body", "--label"}),
}

APPLY_ALLOW: FrozenSet[Tuple[str, str]] = frozenset({("issue", "edit"), ("label", "create"), ("label", "edit")})
APPLY_FLAGS: Dict[Tuple[str, str], FrozenSet[str]] = {
    ("issue", "edit"): frozenset({"--add-label", "--remove-label"}),
    ("label", "create"): frozenset({"--color", "--description"}),
    ("label", "edit"): frozenset({"--color"}),
}
MAX_APPLY_ISSUES = 50
MAX_APPLY_LABELS = 50
_NAME_RE = re.compile(r"[A-Za-z0-9][\w.:-]*")
_COLOR_RE = re.compile(r"[0-9a-fA-F]{6}")
_CONTROL_RE = re.compile("[\x00-\x1f\x7f-\x9f]")
MAX_DESCRIPTION = 100

MAX_DEP_CALLS = 20
MAX_STATUS_CALLS = 1
MAX_DEP_LINKS = MAX_DEP_CALLS // 2  # each link costs two calls: resolve the blocker id, then the write
_REPO_RE = re.compile(r"[A-Za-z0-9][A-Za-z0-9-]*/[A-Za-z0-9_][A-Za-z0-9._-]*")
_ID_RE = re.compile(r"[1-9][0-9]*")

ISSUE_FIELDS = "number,title,state,createdAt,labels,blockedBy"
PR_FIELDS = "number,title,body,isDraft,closingIssuesReferences"
LABEL_LIST_LIMIT = 200
LABEL_FIELDS = "name,color,description"
_STATES = ("open", "closed", "all")


class ModeError(RuntimeError):
    """The requested `gh` call is not permitted by the mode, the allow-list or the caps (never ran)."""


class Gh:
    def __init__(self, cfg, runner: Optional[Callable[..., Any]] = None, max_calls: int = 25, max_writes: int = 1):
        self.cfg = cfg
        self._runner = runner or subprocess.run
        self.max_calls = max_calls
        self.max_writes = max_writes
        self.calls = 0
        self.writes = 0

    def _check_flags(self, verb: Tuple[str, ...], args: Sequence[str]) -> None:
        allowed = ALLOWED_FLAGS.get(verb, frozenset())
        for arg in args:
            if arg.startswith("-") and arg.split("=", 1)[0] not in allowed:
                raise ModeError("flag %r is not allow-listed for gh %s" % (arg.split("=", 1)[0], " ".join(verb)))

    def run(self, verb: Sequence[str], args: Sequence[str], write: bool = False, confirmed: bool = False) -> str:
        """Run one allow-listed `gh` call and return its stdout. Raises ModeError (refused) or RuntimeError
        (the call ran and failed)."""
        verb_t = tuple(verb)
        mode = self.cfg.mode
        if mode == "off":
            raise ModeError("mode off: no gh access (missing/invalid .claude/backlog.yml, or mode: off)")
        allowed = WRITE_ALLOW if write else READ_ALLOW
        if verb_t not in allowed:
            raise ModeError("gh %s is not an allow-listed %s verb" % (" ".join(verb_t), "write" if write else "read"))
        self._check_flags(verb_t, args)
        if write:
            if mode == "propose":
                raise ModeError("mode propose never writes")
            if mode == "write-supervised" and not confirmed:
                raise ModeError("mode write-supervised needs an explicit confirmation for each write")
            if self.writes >= self.max_writes:
                raise ModeError("write cap reached (%d)" % self.max_writes)
        if self.calls >= self.max_calls:
            raise ModeError("call cap reached (%d)" % self.max_calls)
        argv: List[str] = ["gh"] + list(verb_t) + list(args)
        if self.cfg.repo:
            argv += ["-R", self.cfg.repo]
        self.calls += 1
        if write:
            self.writes += 1
        try:
            result = self._runner(argv, capture_output=True, text=True, check=True)
        except (subprocess.CalledProcessError, FileNotFoundError, OSError) as exc:
            raise RuntimeError("gh %s failed: %s" % (" ".join(verb_t), exc)) from exc
        return result.stdout

    def _json_list(self, verb: Tuple[str, str], args: List[str], what: str) -> list:
        out = self.run(verb, args)
        try:
            data = json.loads(out)
        except ValueError as exc:
            raise RuntimeError("failed to fetch %s via gh: %s" % (what, exc)) from exc
        if not isinstance(data, list):
            raise RuntimeError("failed to fetch %s via gh: payload is not a list" % what)
        return data

    def fetch_issues(self, state: str = "open", limit: int = 500, fields: str = ISSUE_FIELDS) -> list:
        """`gh issue list` (read-only). Fails closed on any error and when the result may be truncated."""
        if state not in _STATES:
            raise ModeError("invalid state %r" % state)
        data = self._json_list(
            ("issue", "list"), ["--state", state, "--limit", str(limit), "--json", fields], "issues"
        )
        if len(data) >= limit:
            raise RuntimeError("issue list hit the limit (%d): possible silent truncation, raise the limit" % limit)
        return data

    def _rest_get(self, suffix: str, paginate: bool = False, root: bool = False) -> Any:
        """One REST GET under the repository (native statuses). The argv is built here: no caller flag, no method
        flag, no field. Raises ModeError (refused), CalledProcessError (the call failed) or RuntimeError."""
        if self.cfg.mode == "off":
            raise ModeError("mode off: no gh access (missing/invalid .claude/backlog.yml, or mode: off)")
        repo = self.cfg.repo
        if repo and not _REPO_RE.fullmatch(repo):
            raise ModeError("invalid `repo:` %r (OWNER/NAME)" % repo)
        if self.calls >= self.max_calls:
            raise ModeError("call cap reached (%d)" % self.max_calls)
        path = suffix if root else "repos/%s/%s" % (repo or "{owner}/{repo}", suffix)
        argv: List[str] = ["gh", "api", path]
        if paginate:
            argv += ["--paginate", "--slurp"]
        self.calls += 1
        try:
            result = self._runner(argv, capture_output=True, text=True, check=True)
        except OSError as exc:
            raise RuntimeError("gh api failed: %s" % exc) from exc
        try:
            return json.loads(result.stdout)
        except ValueError as exc:
            raise RuntimeError("gh api returned an unreadable payload for %s: %s" % (suffix, exc)) from exc

    def _check_statuses(self) -> None:
        """The configured intake and ready statuses exist on the repository, else RuntimeError."""
        try:
            data = self._rest_get("planning-statuses")
        except subprocess.CalledProcessError as exc:
            if "(HTTP 404)" in (exc.stderr or ""):
                raise RuntimeError(
                    "native statuses are unavailable on this repository (planning-statuses answered 404)"
                ) from exc
            raise RuntimeError("gh api planning-statuses failed: %s" % exc) from exc
        if not isinstance(data, list):
            raise RuntimeError("gh api planning-statuses: payload is not a list")
        names = [entry.get("name") for entry in data if isinstance(entry, dict)]
        for role in ("intake", "ready"):
            if self.cfg.roles[role] not in names:
                raise RuntimeError("roles.%s: %r is not a status of this repository" % (role, self.cfg.roles[role]))

    def _rest_open_issues(self) -> Dict[int, Tuple[Optional[str], Any]]:
        """`number -> (native status name or None, text)` of every open issue (pull requests skipped)."""
        try:
            pages = self._rest_get("issues?state=open&per_page=100", paginate=True)
        except subprocess.CalledProcessError as exc:
            raise RuntimeError("gh api issues failed: %s" % exc) from exc
        if not isinstance(pages, list) or not all(isinstance(page, list) for page in pages):
            raise RuntimeError("gh api issues: payload is not a list of pages")
        out: Dict[int, Tuple[Optional[str], Any]] = {}
        for entry in (item for page in pages for item in page):
            if not isinstance(entry, dict) or not isinstance(entry.get("number"), int):
                raise RuntimeError("gh api issues: unexpected entry")
            if "pull_request" in entry:
                continue
            status = entry.get("status")
            if status is not None and not (isinstance(status, dict) and isinstance(status.get("name"), str)):
                raise RuntimeError("gh api issues: unexpected status on #%d" % entry["number"])
            out[entry["number"]] = (status["name"] if status else None, entry.get("body"))
        return out

    def fetch_backlog(self, limit: int = 500) -> list:
        """The open issues as the readers see them. With `status_source: native` each one also carries
        `nativeStatus` (None when it has no status) and its text, both from the REST read. Fails closed."""
        if self.cfg.status_source != "native":
            return self.fetch_issues("open", limit)
        self._check_statuses()
        listed = self.fetch_issues("open", limit)
        rest = self._rest_open_issues()
        out = []
        for issue in listed:
            status, text = rest.get(int(issue["number"]), (None, None))
            out.append({**issue, "nativeStatus": status, "body": text})
        return out

    def fetch_issue(self, number: int, with_body: bool = False) -> dict:
        """`gh issue view` of ONE issue (read-only), same fields as the list read. The free text of the issue is
        added only under `with_body=True`; the field string is fixed here, a caller cannot ask for another field.
        Fails closed: a failing call or a payload that is not the requested issue is an error."""
        if isinstance(number, bool) or not isinstance(number, int) or number <= 0:
            raise ModeError("invalid issue number %r" % (number,))
        fields = ISSUE_FIELDS + (",body" if with_body else "")
        out = self.run(("issue", "view"), [str(number), "--json", fields])
        try:
            data = json.loads(out)
        except ValueError as exc:
            raise RuntimeError("failed to fetch issue #%d via gh: %s" % (number, exc)) from exc
        if not isinstance(data, dict) or data.get("number") != number:
            raise RuntimeError("failed to fetch issue #%d via gh: unexpected payload" % number)
        return data

    def fetch_native_status(self, number: int) -> Optional[str]:
        """The native status name of ONE issue (REST GET, read-only), or None when it has none. Fails closed: the
        statuses must exist on the repository, and a payload of another shape is an error."""
        if isinstance(number, bool) or not isinstance(number, int) or number <= 0:
            raise ModeError("invalid issue number %r" % (number,))
        self._check_statuses()
        try:
            data = self._rest_get("issues/%d" % number)
        except subprocess.CalledProcessError as exc:
            raise RuntimeError("gh api issue #%d failed: %s" % (number, exc)) from exc
        if not isinstance(data, dict) or data.get("number") != number:
            raise RuntimeError("gh api issue #%d: unexpected payload" % number)
        status = data.get("status")
        if status is not None and not (isinstance(status, dict) and isinstance(status.get("name"), str)):
            raise RuntimeError("gh api issue #%d: unexpected status" % number)
        return status["name"] if status else None

    def _rest_list(self, suffix: str, what: str) -> list:
        """A paginated REST list (GET only), flattened. Fails closed on any other shape."""
        try:
            pages = self._rest_get(suffix, paginate=True)
        except subprocess.CalledProcessError as exc:
            raise RuntimeError("gh api %s failed: %s" % (what, exc)) from exc
        if not isinstance(pages, list) or not all(isinstance(page, list) for page in pages):
            raise RuntimeError("gh api %s: payload is not a list of pages" % what)
        return [entry for page in pages for entry in page]

    def fetch_rest_open_issues(self) -> list:
        """Every open ISSUE (pull requests skipped) as the REST list returns it: labels, text, `updated_at`, `user`,
        native `status`. REST only, never GraphQL. Fails closed on an entry without a number."""
        out = []
        for entry in self._rest_list("issues?state=open&per_page=100", "issues"):
            if not isinstance(entry, dict) or not isinstance(entry.get("number"), int):
                raise RuntimeError("gh api issues: unexpected entry")
            if "pull_request" not in entry:
                out.append(entry)
        return out

    def fetch_rest_open_prs(self) -> list:
        """Every open pull request (REST): number, title, text, head ref. Fails closed."""
        data = self._rest_list("pulls?state=open&per_page=100", "pulls")
        if not all(isinstance(entry, dict) and isinstance(entry.get("number"), int) for entry in data):
            raise RuntimeError("gh api pulls: unexpected entry")
        return data

    def fetch_blocked_by(self, number: int) -> dict:
        """The native blockers of ONE issue (REST), in the `blockedBy` shape of the promotion check."""
        if isinstance(number, bool) or not isinstance(number, int) or number <= 0:
            raise ModeError("invalid issue number %r" % (number,))
        nodes = []
        for entry in self._rest_list("issues/%d/dependencies/blocked_by?per_page=100" % number, "blocked_by"):
            if not isinstance(entry, dict) or not isinstance(entry.get("number"), int):
                raise RuntimeError("gh api blocked_by #%d: unexpected entry" % number)
            nodes.append({"number": entry["number"], "state": str(entry.get("state", "")).upper()})
        return {"nodes": nodes, "totalCount": len(nodes)}

    def fetch_issue_events(self, number: int) -> list:
        """The events of ONE issue (REST), oldest first. They list labels, assignments and the like, NOT body edits."""
        if isinstance(number, bool) or not isinstance(number, int) or number <= 0:
            raise ModeError("invalid issue number %r" % (number,))
        return self._rest_list("issues/%d/events?per_page=100" % number, "events")

    def fetch_actor(self) -> Optional[str]:
        """The login the CLI is authenticated as (`GET /user`), or None when it cannot be read."""
        try:
            data = self._rest_get("user", root=True)
        except (subprocess.CalledProcessError, RuntimeError):
            return None
        login = data.get("login") if isinstance(data, dict) else None
        return login if isinstance(login, str) and login else None

    def fetch_prs(self, limit: int = 200, fields: str = PR_FIELDS) -> list:
        data = self._json_list(("pr", "list"), ["--state", "open", "--limit", str(limit), "--json", fields], "pull requests")
        if len(data) >= limit:
            raise RuntimeError("pr list hit the limit (%d): possible silent truncation" % limit)
        return data

    def fetch_label_names(self) -> set:
        data = self._json_list(
            ("label", "list"), ["--limit", str(LABEL_LIST_LIMIT), "--json", "name"], "labels"
        )
        if len(data) >= LABEL_LIST_LIMIT:
            raise RuntimeError("label list hit the limit (%d): possible silent truncation" % LABEL_LIST_LIMIT)
        return {str(entry["name"]) for entry in data if isinstance(entry, dict) and entry.get("name")}

    def fetch_labels(self) -> list:
        """`gh label list` with color and description (read-only). Fails closed on a possibly truncated list."""
        data = self._json_list(("label", "list"), ["--limit", str(LABEL_LIST_LIMIT), "--json", LABEL_FIELDS], "labels")
        if len(data) >= LABEL_LIST_LIMIT:
            raise RuntimeError("label list hit the limit (%d): possible silent truncation" % LABEL_LIST_LIMIT)
        return [entry for entry in data if isinstance(entry, dict) and entry.get("name")]

    def create_issue(self, title: str, body: str, labels: Sequence[str], confirmed: bool = False) -> str:
        """The plugin's only write. Returns the URL `gh` prints."""
        args = ["--title=" + title, "--body=" + body] + ["--label=" + label for label in labels]
        return self.run(("issue", "create"), args, write=True, confirmed=confirmed).strip()


class PartialApplyError(RuntimeError):
    """`edit_labels` added the labels, then the removal failed: the issue is half-edited (add done)."""


@dataclass(frozen=True)
class ApplyGrant:
    """What an `ApplyGh` may touch. Data only: minted by `backlog_apply.py` once every apply condition passed."""

    repo: str
    digest: str
    snapshot_sha: str
    issues: FrozenSet[int]
    labels: FrozenSet[str]
    refused_adds: FrozenSet[str]


class ApplyGh:
    """The label-write chokepoint: `issue edit` (add/remove labels), `label create` and `label edit --color`, nothing else."""

    def __init__(self, cfg, grant: ApplyGrant, runner: Optional[Callable[..., Any]] = None):
        if not isinstance(grant, ApplyGrant):
            raise ModeError("an ApplyGrant is required")
        if cfg.mode not in ("write-supervised", "free"):
            raise ModeError("mode %s never writes" % cfg.mode)
        if not cfg.repo or grant.repo != cfg.repo:
            raise ModeError("the grant does not belong to the repo of the config")
        self.cfg = cfg
        self.grant = grant
        self._runner = runner or subprocess.run
        self.max_calls = 2 * MAX_APPLY_ISSUES + MAX_APPLY_LABELS
        self.calls = 0
        self._issues_touched: set = set()
        self._labels_created: set = set()
        self._labels_recolored: set = set()

    @staticmethod
    def _check_name(name: Any) -> str:
        if not isinstance(name, str) or not _NAME_RE.fullmatch(name):
            raise ModeError("invalid label name %r" % (name,))
        return name

    def _check_issue(self, issue: Any) -> int:
        if isinstance(issue, bool) or not isinstance(issue, int) or issue <= 0:
            raise ModeError("invalid issue number %r" % (issue,))
        if issue not in self.grant.issues:
            raise ModeError("issue #%d is not covered by the grant" % issue)
        return issue

    def _run(self, verb: Sequence[str], args: Sequence[str]) -> str:
        verb_t = tuple(verb)
        if verb_t not in APPLY_ALLOW:
            raise ModeError("gh %s is not an allow-listed apply verb" % " ".join(verb_t))
        allowed = APPLY_FLAGS[verb_t]
        for arg in args:
            if arg.startswith("-") and arg.split("=", 1)[0] not in allowed:
                raise ModeError("flag %r is not allow-listed for gh %s" % (arg.split("=", 1)[0], " ".join(verb_t)))
        if self.calls >= self.max_calls:
            raise ModeError("call cap reached (%d)" % self.max_calls)
        argv: List[str] = ["gh"] + list(verb_t) + list(args) + ["-R", self.cfg.repo]
        self.calls += 1
        try:
            result = self._runner(argv, capture_output=True, text=True, check=True)
        except (subprocess.CalledProcessError, FileNotFoundError, OSError) as exc:
            raise RuntimeError("gh %s failed: %s" % (" ".join(verb_t), exc)) from exc
        return result.stdout

    def edit_labels(self, issue: int, add: Sequence[str], remove: Sequence[str]) -> None:
        """Add, THEN remove, labels of one granted issue: two sequential calls, each only when non-empty."""
        add_l, remove_l = list(add), list(remove)
        self._check_issue(issue)
        if not add_l and not remove_l:
            raise ModeError("nothing to change on #%d" % issue)
        for name in add_l + remove_l:
            self._check_name(name)
        if len(set(add_l)) != len(add_l) or len(set(remove_l)) != len(remove_l) or set(add_l) & set(remove_l):
            raise ModeError("add and remove lists must be duplicate-free and disjoint")
        refused = sorted(set(add_l) & self.grant.refused_adds)
        if refused:
            raise ModeError("adding %s stays a human triage decision" % ", ".join(refused))
        if issue not in self._issues_touched and len(self._issues_touched) >= MAX_APPLY_ISSUES:
            raise ModeError("batch cap reached (%d issues)" % MAX_APPLY_ISSUES)
        self._issues_touched.add(issue)
        if add_l:
            self._run(("issue", "edit"), [str(issue), "--add-label=" + ",".join(add_l)])
        if remove_l:
            try:
                self._run(("issue", "edit"), [str(issue), "--remove-label=" + ",".join(remove_l)])
            except RuntimeError as exc:
                if add_l:
                    raise PartialApplyError(str(exc)) from exc
                raise

    def create_label(self, name: str, color: str, description: str = "") -> None:
        self._check_name(name)
        if name not in self.grant.labels:
            raise ModeError("label %r is not covered by the grant" % name)
        if not isinstance(color, str) or not _COLOR_RE.fullmatch(color):
            raise ModeError("invalid label color %r" % (color,))
        if not isinstance(description, str) or len(description) > MAX_DESCRIPTION or _CONTROL_RE.search(description):
            raise ModeError("invalid label description")
        if name not in self._labels_created and len(self._labels_created) >= MAX_APPLY_LABELS:
            raise ModeError("batch cap reached (%d labels)" % MAX_APPLY_LABELS)
        self._labels_created.add(name)
        args = [name, "--color=" + color]
        if description:
            args.append("--description=" + description)
        self._run(("label", "create"), args)

    def recolor_label(self, name: str, color: str) -> None:
        """Change the color of one granted label (`label edit --color`): no rename, no description."""
        self._check_name(name)
        if name not in self.grant.labels:
            raise ModeError("label %r is not covered by the grant" % name)
        if not isinstance(color, str) or not _COLOR_RE.fullmatch(color):
            raise ModeError("invalid label color %r" % (color,))
        if name not in self._labels_recolored and len(self._labels_recolored) >= MAX_APPLY_LABELS:
            raise ModeError("batch cap reached (%d labels)" % MAX_APPLY_LABELS)
        self._labels_recolored.add(name)
        self._run(("label", "edit"), [name, "--color=" + color])


class DepGh:
    """The dependency-write chokepoint: three REST `gh api` shapes, nothing else."""

    def __init__(self, cfg, runner: Optional[Callable[..., Any]] = None, max_calls: int = MAX_DEP_CALLS):
        if cfg.mode not in ("write-supervised", "free"):
            raise ModeError("mode %s never writes" % cfg.mode)
        if not isinstance(cfg.repo, str) or not _REPO_RE.fullmatch(cfg.repo):
            raise ModeError("a valid `repo:` (OWNER/NAME) is required to write dependencies")
        self.cfg = cfg
        self._runner = runner or subprocess.run
        self.max_calls = max_calls
        self.calls = 0

    @staticmethod
    def _check_number(number: Any) -> int:
        if isinstance(number, bool) or not isinstance(number, int) or number <= 0:
            raise ModeError("invalid issue number %r" % (number,))
        return number

    def _run(self, args: Sequence[str]) -> str:
        if self.calls >= self.max_calls:
            raise ModeError("call cap reached (%d)" % self.max_calls)
        argv: List[str] = ["gh", "api"] + list(args)
        self.calls += 1
        try:
            result = self._runner(argv, capture_output=True, text=True, check=True)
        except (subprocess.CalledProcessError, FileNotFoundError, OSError) as exc:
            raise RuntimeError("gh api failed: %s" % exc) from exc
        return result.stdout

    def issue_id(self, number: int) -> int:
        """The REST id of an issue (the dependency endpoints take that id, not the number). Fails closed."""
        self._check_number(number)
        out = self._run(["repos/%s/issues/%d" % (self.cfg.repo, number), "--jq", ".id"]).strip()
        if not _ID_RE.fullmatch(out):
            raise RuntimeError("gh api returned no usable id for issue #%d" % number)
        return int(out)

    def _pair(self, number: int, blocker: int) -> None:
        self._check_number(number)
        self._check_number(blocker)
        if number == blocker:
            raise ModeError("an issue cannot block itself (#%d)" % number)

    def add_blocked_by(self, number: int, blocker: int) -> None:
        self._pair(number, blocker)
        blocker_id = self.issue_id(blocker)
        self._run([
            "-X", "POST", "repos/%s/issues/%d/dependencies/blocked_by" % (self.cfg.repo, number),
            "-F", "issue_id=%d" % blocker_id,
        ])

    def remove_blocked_by(self, number: int, blocker: int) -> None:
        self._pair(number, blocker)
        blocker_id = self.issue_id(blocker)
        self._run(["-X", "DELETE", "repos/%s/issues/%d/dependencies/blocked_by/%d" % (self.cfg.repo, number, blocker_id)])


class StatusGh:
    """The native-status write chokepoint: ONE REST `gh api` PATCH shape, two allowed names, nothing else."""

    def __init__(self, cfg, runner: Optional[Callable[..., Any]] = None, max_calls: int = MAX_STATUS_CALLS):
        if cfg.mode not in ("write-supervised", "free"):
            raise ModeError("mode %s never writes" % cfg.mode)
        if cfg.status_source != "native":
            raise ModeError("the native status is written only with `status_source: native`")
        if not isinstance(cfg.repo, str) or not _REPO_RE.fullmatch(cfg.repo):
            raise ModeError("a valid `repo:` (OWNER/NAME) is required to write a status")
        self.cfg = cfg
        self._runner = runner or subprocess.run
        self.max_calls = max_calls
        self.calls = 0

    def _run(self, args: Sequence[str]) -> None:
        if self.calls >= self.max_calls:
            raise ModeError("call cap reached (%d)" % self.max_calls)
        argv: List[str] = ["gh", "api"] + list(args)
        self.calls += 1
        try:
            self._runner(argv, capture_output=True, text=True, check=True)
        except (subprocess.CalledProcessError, FileNotFoundError, OSError) as exc:
            raise RuntimeError("gh api failed: %s" % exc) from exc

    def set_status(self, number: int, status: str) -> None:
        """PATCH the status of one issue. The answer is never read (its shape is not observed): the caller checks
        the result with `Gh.fetch_native_status`."""
        if isinstance(number, bool) or not isinstance(number, int) or number <= 0:
            raise ModeError("invalid issue number %r" % (number,))
        if status not in (self.cfg.roles["intake"], self.cfg.roles["ready"]):
            raise ModeError("status %r is not one the plugin writes (roles.intake, roles.ready)" % (status,))
        self._run(["-X", "PATCH", "repos/%s/issues/%d" % (self.cfg.repo, number), "-f", "status=" + status])
