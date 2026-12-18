"""Resolve registered host Rust and Flutter anchors against the test sources.

This reads declarations without running them, and fails closed: an anchor is
resolved only when a declaration is proven to produce it. A source shape that is
not understood here leaves the anchor unresolved.
"""
import itertools
import re

# The two loops whose values are not a literal list in their own header.
CORPUS_TEST = "test/review_display_fixture_test.dart"
CORPUS_ROOT = "const _root = '../fixtures/review-display';"
CORPUS_PREFIX = "const _linkedTexPrefix = 'pq/';"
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


class DartSource:
    def __init__(self, root, path):
        self.root, self.path = root, path
        source = (root / "app" / path).read_text()
        self.code, self.strings = mask(source, dart=True)
        # Comments removed, literals intact.
        self.text = list(self.code)
        for start, (end, _) in self.strings.items():
            self.text[start:end] = source[start:end]
        self.text = "".join(self.text)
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
        """(name template, enclosing for headers) of every test that main declares."""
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
                    yield " ".join(names), loops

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
            linked = [path for path in files if path.startswith("pq/")]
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

    def declares(self, anchor):
        """Whether a declared test is proven to have a name starting with `anchor`."""
        for template, loops in self.declarations():
            head = INTERPOLATION.split(template)[0]
            if head.startswith(anchor):
                return True
            expressions = list(dict.fromkeys(INTERPOLATION.findall(template)))
            domains = [self.values(expression, loops) for expression in expressions]
            if not expressions or None in domains:
                continue
            for chosen in itertools.product(*domains):
                value = dict(zip(expressions, chosen))
                if INTERPOLATION.sub(lambda match: value[match[0]], template).startswith(anchor):
                    return True
        return False


ITEM = re.compile(r"(#!?\[)|\bmod\s+(\w+)\s*([;{])|\bfn\s+(\w+)|([{};])")


def rust_tests(path, modules=(), mod_rs=True):
    """Module paths of the tests libtest collects from this file and its modules."""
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
                yield "::".join(("", *modules, *blocks, function))
        elif punctuation == "{":
            blocks.append(None)
        elif punctuation == "}" and blocks:
            blocks.pop()
        attributes = []


def crate_roots(root, argv):
    """The crate root files that a registered `cargo test -p` command compiles."""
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
            tests = [test for path in crate_roots(root, row["argv"]) if path.is_file()
                     for test in rust_tests(path)]
            unresolved += [anchor for anchor in row["anchorSuffixes"]
                           if not any(test.endswith(anchor) for test in tests)]
    return unresolved
