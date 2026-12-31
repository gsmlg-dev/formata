"""Check Formata's opt-in internal DTD profile against W3C XML 1.0 and Expat."""

import hashlib
import json
import pathlib
import re
import subprocess
import sys
import tarfile
import xml.etree.ElementTree as ET
from tempfile import TemporaryDirectory

# Reuse the existing archive pin without creating files in the source checkout.
sys.dont_write_bytecode = True
from check_xml_conformance import CATALOGS, DOCTYPES, SHA256

# A conservative filter on the pinned bytes, independent of Formata's results.
# A few tests place the marker inside a comment, PI or CDATA. These are useful
# controls: the parser must leave their doctype field empty.
OUT_OF_SCOPE = re.compile(
    rb"\b(?:SYSTEM|PUBLIC|NOTATION|NDATA)\b|<!\[\s*(?:IGNORE|INCLUDE)|<!ENTITY\s+%|%[\w.-]+;"
)


def cases(archive):
    for catalog in [*CATALOGS, "ibm/ibm_oasis_invalid.xml"]:
        path = pathlib.PurePosixPath("xmlconf") / catalog
        xml = archive.extractfile(str(path)).read()
        if catalog.startswith("sun/"):
            xml = b"<suite>" + xml.split(b"?>", 1)[1] + b"</suite>"
        for test in ET.fromstring(xml).iter("TEST"):
            if test.get("TYPE") not in ("valid", "invalid", "not-wf"):
                continue
            if "5" not in test.get("EDITION", "5").split() or test.get("NAMESPACE") == "no":
                continue
            if test.get("VERSION", "1.0") != "1.0" or test.get("ENTITIES", "none") != "none":
                continue
            src = archive.extractfile(str(path.parent / test.attrib["URI"])).read()
            if not any(marker in src for marker in DOCTYPES):
                continue
            if OUT_OF_SCOPE.search(src.replace(b"\0", b"")):
                continue
            output = test.get("OUTPUT")
            golden = archive.extractfile(str(path.parent / output)).read() if output else None
            yield test.attrib["ID"], test.attrib["TYPE"], src, golden


class Tree(ET.TreeBuilder):
    doctype_name = None

    def doctype(self, name, pubid, sysid):
        if pubid is not None or sysid is not None:
            raise ValueError("unexpected external identifier in the internal profile")
        self.doctype_name = name


def element(node):
    # Preserve mixed content order, expanded names and defaulted attributes.
    # ElementTree coalesces adjacent text, ignoring comments and PIs.
    children = [node.text] if node.text else []
    for child in node:
        children.append(element(child))
        if child.tail:
            children.append(child.tail)
    return [node.tag, node.attrib, children]


def reference(src):
    tree = Tree()
    root = ET.fromstring(src, parser=ET.XMLParser(target=tree))
    return [tree.doctype_name, element(root)]


def run(path):
    if hashlib.sha256(path.read_bytes()).hexdigest() != SHA256:
        raise SystemExit("Expected the original W3C xmlts20130923.tar.gz archive")
    with tarfile.open(path) as archive, TemporaryDirectory() as directory:
        index = []
        checked = 0
        for i, (name, kind, src, golden) in enumerate(cases(archive)):
            # W3C labels determine acceptance. 'invalid' indicates a validity
            # error, so a non-validating parser must still accept the input.
            expected = None if kind == "not-wf" else reference(src)
            if expected is not None and golden is not None:
                if expected[1] != element(ET.fromstring(golden)):
                    raise ValueError(f"{name}: ElementTree disagrees with W3C output")
                checked += 1
            (pathlib.Path(directory) / str(i)).write_bytes(src)
            index.append(json.dumps([str(i), name, kind, expected]) + "\n")
        if checked != 232:
            raise ValueError(f"expected 232 W3C output comparisons, got {checked}")
        (pathlib.Path(directory) / "index").write_text("".join(index), encoding="utf-8")
        subprocess.run(
            ["mix", "run", "--no-start", "scripts/check_xml_dtd_conformance.exs", directory],
            check=True,
        )


if __name__ == "__main__":
    run(pathlib.Path(sys.argv[1]))
