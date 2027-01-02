"""Resolve registered host Rust and Flutter anchors against the test sources.

This reads declarations without running them, and fails closed: an anchor is
resolved only when a declaration is proven to produce it. A source shape that is
not understood here leaves the anchor unresolved.
"""
import functools
import itertools
import re

# The two loops whose values are not a literal list in their own header.
CORPUS_TEST = "test/review_display_fixture_test.dart"
CORPUS_ROOT = "const _root = '../fixtures/review-display';"
CORPUS_PREFIX = "const _linkedTexPrefix = 'coin/';"
CORPUS_LISTING = """
    final files = Directory(_root).listSync(recursive: true).whereType<File>()
        .map((file) => file.path.substring(_root.length + 1)).toList()..sort();
"""
CORPUS_SPLIT = """
    final linkedTex = [
      for (final path in files) if (path.startsWith(_linkedTexPrefix)) path,
    ];
    files.removeWhere(linkedTex.contains);
"""
VIEWPORT_SUPPORT = "support/design_capture.dart"
INTERPOLATION = re.compile(r"\$\{[^}]*\}|\$\w+")


def string_end(source, start, dart):
    """The index after the string literal that opens at `start`."""
    raw = start > 0 and source[start - 1] == "r"
    quote = source[start]
    if dart and source.startswith(quote * 3, start):
        quote *= 3
    index = start + len(quote)
    while index < len(source) and not source.startswith(quote, index):
        if source[index] == "\\" and not raw:
            index += 2
        elif dart and not raw and source.startswith("${", index):
            depth, index = 1, index + 2
            while index < len(source) and depth:
                if source[index] in "'\"":
                    index = string_end(source, index, dart)
                    continue
                depth += {"{": 1, "}": -1}.get(source[index], 0)
                index += 1
        else:
            index += 1
    return index + len(quote)


@functools.lru_cache(maxsize=None)
def mask(source, dart):
    """Blank comments and literal contents, keeping offsets; return the literals."""
    code, strings, index = list(source), {}, 0

    def blank(start, end):
        for position in range(start, min(end, len(code))):
            if code[position] != "\n":
                code[position] = " "

    while index < len(source):
        if source.startswith("//", index):
            end = source.find("\n", index)
            end = len(source) if end < 0 else end
            blank(index, end)
        elif source.startswith("/*", index):
            depth, end = 1, index + 2
            while end < len(source) and depth:
                step = {"/*": 1, "*/": -1}.get(source[end:end + 2], 0)
                depth, end = depth + step, end + (2 if step else 1)
            blank(index, end)
        elif not dart and (raw := re.compile(r'(?<!\w)b?r(#*)"').match(source, index)):
            end = source.find('"' + raw[1], raw.end())
            end = len(source) if end < 0 else end + 1 + len(raw[1])
            strings[index] = (end, source[raw.end():end - 1 - len(raw[1])])
            blank(index + 1, end - 1)
        elif source[index] == '"' or (dart and source[index] == "'"):
            end = string_end(source, index, dart)
            width = 3 if dart and source.startswith(source[index] * 3, index) else 1
            strings[index] = (end, source[index + width:end - width])
            blank(index + width, end - width)
        elif not dart and (char := re.compile(r"'(?:\\.[^'\n]*|[^\\'\n])'").match(source, index)):
            end = char.end()
            blank(index + 1, end - 1)
        else:
            end = index + 1
        index = end
    return "".join(code), strings


@functools.lru_cache(maxsize=None)
def pairs(code):
    """Matching bracket positions, and the brackets that enclose each position."""
    closes, stack, enclosing = {}, [], []
    for index, character in enumerate(code):
        enclosing.append(tuple(stack))
        if character in "([{":
            stack.append(index)
        elif character in ")]}" and stack:
            closes[stack.pop()] = index
    return closes, enclosing


def squeeze(text):
    return re.sub(r"\s+", "", text)


def readable(source, code, strings):
    """The masked code with its literals restored, so only comments are gone."""
    text = list(code)
    for start, (end, _) in strings.items():
        text[start:end] = source[start:end]
    return "".join(text)


def unconditional(code, text, body, statement):
    """The `for` headers around each place the block at `body` always runs `statement`.

    Layout and trailing commas are ignored. A statement under anything but a
    `for` loop, or after a `return`, `break` or `continue`, does not count.
    """
    closes, enclosing = pairs(code)
    tokens = re.findall(r"\w+|\S", statement)
    pattern = "".join((r",?\s*" if token in ")]}" else r"\s*") + re.escape(token)
                      for token in tokens).removeprefix(r"\s*")
    for match in re.compile(pattern).finditer(text, body + 1, closes.get(body, body)):
        start = match.start()
        if code[:start].rstrip()[-1:] not in ("{", "}", ";"):
            continue
        if re.search(r"\b(return|break|continue)\b", code[body:start]):
            continue
        headers = []
        for brace in enclosing[start]:
            if brace <= body or code[brace] != "{":
                continue
            loop = re.search(r"(?:^|(?<=[{};]))\s*for\b[^{};]*$", code[:brace])
            if not loop:
                break
            headers.append(text[loop.start():brace])
        else:
            yield headers


class DartSource:
    def __init__(self, root, path):
        self.root, self.path = root, path
        source = (root / "app" / path).read_text()
        self.code, self.strings = mask(source, dart=True)
        self.text = readable(source, self.code, self.strings)
        self.closes, self.enclosing = pairs(self.code)
        self.opens = {end: start for start, end in self.closes.items()}

    def block(self, brace):
        """What opened this brace: main, a for header, a group, or None."""
        head = self.code[:brace].rstrip()
        if re.search(r"\bmain\(\)(\s*async)?$", head):
            return ("main",)
        callback = re.search(r"\(\s*\)(\s*async)?$", head)
        if callback:
            outer = self.enclosing[brace]
            if outer and re.search(r"(?<![\w.$])group$", self.code[:outer[-1]]):
                return ("group", outer[-1])
        if head.endswith(")"):
            paren = self.opens.get(len(head) - 1)
            loop = paren is not None and re.search(r"(?<![\w.$])for\s*$", self.code[:paren])
            # A loop that is itself conditional proves nothing.
            if loop and self.code[:loop.start()].rstrip()[-1:] in ("{", "}", ";"):
                return ("for", self.text[paren + 1:len(head) - 1])
        return None

    def literals(self, paren):
        """The adjacent string literals that start a call's argument list."""
        index, value = paren + 1, []
        while True:
            index = re.compile(r"\s*").match(self.code, index).end()
            if index not in self.strings:
                break
            index, content = self.strings[index]
            value.append(re.sub(r"\\(.)", r"\1", content))
        return "".join(value) if value and self.code.startswith(",", index) else None

    def declarations(self):
        """(name template, enclosing for headers, call) of every test main declares."""
        for call in re.finditer(r"(?<![\w.$])(?:test|testWidgets)(\()", self.code):
            head = self.code[:call.start()].rstrip()
            if head and head[-1] not in "{};":
                continue
            name = self.literals(call.start(1))
            names, loops, inside_main = [name], [], False
            for bracket in self.enclosing[call.start()]:
                if self.code[bracket] != "{":
                    continue
                block = self.block(bracket)
                if block is None:
                    break
                if block[0] == "main":
                    inside_main = True
                elif block[0] == "for":
                    if re.search(r"\b(continue|break|return)\b", self.code[bracket:call.start()]):
                        break
                    loops.append(block[1])
                else:
                    names.insert(-1, self.literals(block[1]))
            else:
                if inside_main and None not in names:
                    yield " ".join(names), loops, call.start(1)

    def main_statements(self):
        """main's own statements, without its test calls and for blocks."""
        main = re.search(r"\bmain\(\)\s*(\{)", self.code)
        if not main or main.start(1) not in self.closes:
            return ""
        index, end, kept = main.start(1) + 1, self.closes[main.start(1)], []
        skipped = re.compile(r"(?<![\w.$])(?:(for)\s*|test|testWidgets)(\()")
        while call := skipped.search(self.code, index, end):
            after = self.closes.get(call.start(2), end) + 1
            if call[1]:
                brace = re.compile(r"\s*\{").match(self.code, after)
                # A collection `for` has no block and stays part of its statement.
                if not brace:
                    kept.append(self.text[index:call.end()])
                    index = call.end()
                    continue
                after = self.closes.get(brace.end() - 1, end) + 1
            elif self.code.startswith(";", after):
                after += 1
            kept.append(self.text[index:call.start()])
            index = after
        kept.append(self.text[index:end])
        return "".join(kept)

    def corpus_values(self, name):
        """The fixtures a corpus loop walks, while main builds its lists as expected."""
        if self.path != CORPUS_TEST or CORPUS_ROOT not in self.text:
            return None
        statements = squeeze(self.main_statements())
        directory = self.root / "fixtures/review-display"
        files = sorted(path.relative_to(directory).as_posix()
                       for path in directory.rglob("*") if path.is_file())
        if statements == squeeze(CORPUS_LISTING):
            return files if name == "files" else None
        if statements == squeeze(CORPUS_LISTING + CORPUS_SPLIT) and CORPUS_PREFIX in self.text:
            linked = [path for path in files if path.startswith("coin/")]
            return {"files": [path for path in files if path not in linked],
                    "linkedTex": linked}.get(name)
        return None

    def viewport_names(self, indices):
        """Default names of the indexed captureViewports entries."""
        if f"import '{VIEWPORT_SUPPORT}';" not in self.text:
            return None
        support = DartSource(self.root, "test/" + VIEWPORT_SUPPORT)
        start = re.search(r"\bconst captureViewports = <CaptureViewport>(\[)", support.code)
        if not start:
            return None
        end = support.closes.get(start.start(1), 0)
        records = [support.text[index:support.closes.get(index, index)]
                   for index in range(start.end(), end)
                   if support.code[index] == "(" and support.enclosing[index][-1] == start.start(1)]
        names = []
        for index in indices:
            if index >= len(records):
                return None
            # _rulesCapture is a dart-define the required run does not set.
            name = re.search(r"\bname:\s*(?:_rulesCapture\s*\?\s*'[^']*'\s*:\s*)?'([^'$]*)'\s*,",
                             records[index])
            if not name:
                return None
            names.append(name[1])
        return names

    def values(self, expression, loops):
        """Every value an interpolation can take, or None when that is unproven."""
        variable = re.fullmatch(r"\$(\w+)|\$\{(\w+)\.name\}", expression)
        if not variable:
            return None
        plain, record = variable.groups()
        for header in reversed(loops):
            loop = re.fullmatch(r"\s*final\s+(\w+)\s+in\s+(.*?)\s*", header, re.S)
            if not loop or loop[1] != (plain or record):
                continue
            source = squeeze(loop[2])
            if plain:
                if re.fullmatch(r"\[('[^'$\\]*',?)+\]", source):
                    return re.findall(r"'([^']*)'", loop[2])
                return self.corpus_values(source)
            if re.fullmatch(r"\[(captureViewports\[\d+\],?)+\]", source):
                return self.viewport_names(int(index) for index in re.findall(r"\[(\d+)\]", source))
            return None
        return None

    def compares(self, anchor, expected):
        """Whether the test declared as `anchor` always runs the `expected` statement."""
        for paren in self.matching(anchor):
            _, enclosing = pairs(self.code)
            body = next((index for index in range(paren, self.closes.get(paren, paren))
                         if self.code[index] == "{" and enclosing[index][-1] == paren), None)
            if body is not None and [] in unconditional(self.code, self.text, body, expected):
                return True
        return False

    def declares(self, anchor):
        """Whether a declared test is proven to have a name starting with `anchor`."""
        return next(self.matching(anchor), None) is not None

    def matching(self, anchor):
        """The calls that declare a test proven to have a name starting with `anchor`."""
        for template, loops, call in self.declarations():
            head = INTERPOLATION.split(template)[0]
            if head.startswith(anchor):
                yield call
                continue
            expressions = list(dict.fromkeys(INTERPOLATION.findall(template)))
            domains = [self.values(expression, loops) for expression in expressions]
            if not expressions or None in domains:
                continue
            for chosen in itertools.product(*domains):
                value = dict(zip(expressions, chosen))
                if INTERPOLATION.sub(lambda match: value[match[0]], template).startswith(anchor):
                    yield call
                    break


ITEM = re.compile(r"(#!?\[)|\bmod\s+(\w+)\s*([;{])|\bfn\s+(\w+)|([{};])")


def rust_tests(path, modules=(), mod_rs=True):
    """(module path, file, body brace) of each test libtest collects from here."""
    code, strings = mask(path.read_text(), dart=False)
    closes, _ = pairs(code)
    own = path.parent if mod_rs else path.parent / path.stem
    blocks, attributes, index = [], [], 0
    while item := ITEM.search(code, index):
        index = item.end()
        opening, module, body, function, punctuation = item.groups()
        if opening:
            end = closes.get(item.end() - 1, len(code))
            text = squeeze(code[item.end():end])
            literal = next((strings[at][1] for at in range(item.end(), end) if at in strings), None)
            # An unevaluated cfg could remove the item, so only cfg(test) counts.
            if text.startswith("cfg(") and (text != "cfg(test)" or literal is not None):
                text = "disabled"
            if opening == "#![" and text == "disabled":
                return
            attributes.append((text, literal))
            index = end + 1
            continue
        names = [name for name, _ in attributes]
        live = None not in blocks and "disabled" not in names
        if module:
            if body == "{":
                blocks.append(module if live else None)
            elif live:
                inline = tuple(blocks)
                moved = next((value for name, value in attributes if name.startswith("path=")), None)
                if moved:
                    base = own.joinpath(*inline) if inline else path.parent
                    target, nested = base / moved, True
                else:
                    target, nested = own.joinpath(*inline, module + ".rs"), False
                    if not target.is_file():
                        target, nested = own.joinpath(*inline, module, "mod.rs"), True
                if target.is_file():
                    yield from rust_tests(target, (*modules, *inline, module), nested)
        elif function:
            tested = any(name == "test" or name.startswith("tokio::test") for name in names)
            if live and tested and not any("ignore" in name for name in names):
                yield "::".join(("", *modules, *blocks, function)), path, code.find("{", index)
        elif punctuation == "{":
            blocks.append(None)
        elif punctuation == "}" and blocks:
            blocks.pop()
        attributes = []


def crate_roots(root, argv):
    """The crate root files that a registered Cargo test command compiles."""
    if "--manifest-path" in argv:
        crate = (root / argv[argv.index("--manifest-path") + 1]).parent
    else:
        crate = root / "crates" / argv[argv.index("-p") + 1]
    if "--bin" in argv:
        return [crate / "src/bin" / (argv[argv.index("--bin") + 1] + ".rs")]
    targets = [crate / "src/lib.rs", crate / "src/main.rs"]
    for directory in (crate / "src/bin", crate / "tests"):
        targets += [*sorted(directory.glob("*.rs")), *sorted(directory.glob("*/main.rs"))]
    return [path for path in targets if path.is_file()]


def unresolved_anchors(root, rows):
    """Registered host Rust and Flutter anchors that no declared test proves."""
    unresolved, sources = [], {}
    for row in rows:
        if not row["id"].startswith("host."):
            continue
        for anchor in row.get("anchorPrefixes", []):
            path, name = anchor.split(": ", 1)
            if path not in sources and (root / "app" / path).is_file():
                sources[path] = DartSource(root, path)
            if path not in sources or not sources[path].declares(name):
                unresolved.append(anchor)
        if row.get("format") == "rust" and row.get("anchorSuffixes"):
            tests = [name for path in crate_roots(root, row["argv"]) if path.is_file()
                     for name, _, _ in rust_tests(path)]
            unresolved += [anchor for anchor in row["anchorSuffixes"]
                           if not any(test.endswith(anchor) for test in tests)]
    return unresolved


# Every file under fixtures/review-display needs a Flutter comparison and a Rust
# producer check that are registered by name. The expectation comes from the
# directory, so removing a test together with its anchor is still reported.
FIXTURES = "fixtures/review-display"
FLUTTER_ROW, RUST_ROW = "host.flutter", "host.test-vault-mobile"
# By fixture prefix: the test title and the comparison it must run.
COMPARISONS = {
    "coin/": ("a linked TEX route presents the Rust review values",
            "expect(_linkedTex(review), file['display']);"),
    "": ("decoded review presents the Rust review values",
         "expect(_presented(review), file['display']);"),
}
PRODUCERS = "crates/vizor-vault-mobile/src/round_api/tests/review_display.rs"
REFERENCED_PRODUCERS = "crates/vizor-vault-mobile/src/round_api/tests/independent_native_reviews.rs"
# Each step from a producer test's call down to the byte comparison.
CHAIN = {
    "referenced": [
        (REFERENCED_PRODUCERS, "check", "super::review_display::check_referenced(path, capture);"),
        (PRODUCERS, "check_referenced", "write(path, file);")],
    "embedded": [(PRODUCERS, "check_embedded", "write(path, file);")],
    "linked": [],
}
COMPARE = (PRODUCERS, "write", "crate::adapter_contracts::check_file(&root().join(path), &bytes);")


def rust_source(path):
    source = path.read_text()
    code, strings = mask(source, dart=False)
    return code, readable(source, code, strings)


def chain_holds(root, kind):
    """Whether the helpers between a producer test and the comparison still call on."""
    for path, function, statement in [*CHAIN[kind], COMPARE]:
        if not (root / path).is_file():
            return False
        code, text = rust_source(root / path)
        found = re.search(rf"\bfn\s+{function}\b[^{{;]*(\{{)", code)
        if not found or [] not in unconditional(code, text, found.start(1), statement):
            return False
    return True


def string_list(text, name):
    found = re.search(rf"\bconst {name}: \[&str; \d+\] = \[([^\]]*)\];", text)
    return re.findall(r'"([^"]*)"', found[1]) if found else []


def produces(root, fixture, path, body):
    """Whether the test body at `body` of `path` checks this fixture's display file."""
    code, text = rust_source(path)
    _, producers = rust_source(root / PRODUCERS)

    def runs(statement, loop_item=""):
        return any(not loop_item or any(re.search(loop_item, header) for header in headers)
                   for headers in unconditional(code, text, body, statement))

    linked = string_list(producers, "COIN_LINKED_TEX")
    if fixture in linked:
        return (path == root / PRODUCERS and chain_holds(root, "linked")
                and runs('write(path, json!({"review": shown, "display": display}));',
                         rf"\(\s*COIN_LINKED_TEX\[{linked.index(fixture)}\]\s*,"))
    embedded = string_list(producers, "EMBEDDED")
    if fixture in embedded:
        return (path == root / PRODUCERS and chain_holds(root, "embedded")
                and runs(f"check_embedded(EMBEDDED[{embedded.index(fixture)}], &capture);"))
    if not chain_holds(root, "referenced"):
        return False
    call = "check" if path == root / REFERENCED_PRODUCERS else "independent_native_reviews::check"
    if runs(f'{call}("{fixture}", &capture);'):
        return True
    case = re.fullmatch(r"payments/(.+)\.json", fixture)
    return bool(case) and runs(f'{call}(&format!("payments/{{case}}.json"), &capture);',
                               rf'\(\s*"{re.escape(case[1])}"\s*,')


def uncovered_display_fixtures(root, rows):
    """`flutter <fixture>` or `rust <fixture>` for each registered check that is missing."""
    registered = {row["id"]: row for row in rows}
    directory = root / FIXTURES
    fixtures = sorted(path.relative_to(directory).as_posix()
                      for path in directory.rglob("*") if path.is_file())
    if not fixtures:
        return ["no display fixtures"]
    anchors = set(registered.get(FLUTTER_ROW, {}).get("anchorPrefixes", []))
    dart = DartSource(root, CORPUS_TEST) if (root / "app" / CORPUS_TEST).is_file() else None
    specification = registered.get(RUST_ROW, {})
    suffixes = specification.get("anchorSuffixes", [])
    tests = [(path, body) for crate_root in (crate_roots(root, specification["argv"]) if suffixes else [])
             if crate_root.is_file() for name, path, body in rust_tests(crate_root)
             if any(name.endswith(suffix) for suffix in suffixes)]
    uncovered = []
    for fixture in fixtures:
        title, comparison = COMPARISONS["coin/" if fixture.startswith("coin/") else ""]
        name = f"{title}: {fixture}"
        # The full name must be registered: a shorter prefix outlives one case.
        if f"{CORPUS_TEST}: {name}" not in anchors or not dart or not dart.compares(name, comparison):
            uncovered.append("flutter " + fixture)
        if not any(produces(root, fixture, path, body) for path, body in tests):
            uncovered.append("rust " + fixture)
    return uncovered
