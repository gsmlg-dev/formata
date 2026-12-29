"""Run the supported XML 1.0 / Namespaces profile of the W3C 20130923 suite."""

import hashlib
import pathlib
import re
import subprocess
import sys
import tarfile
import xml.etree.ElementTree as ET
from tempfile import TemporaryDirectory

SHA256 = "9b61db9f5dbffa545f4b8d78422167083a8568c59bd1129f94138f936cf6fc1f"
CATALOGS = [
    "xmltest/xmltest.xml",
    "eduni/namespaces/1.0/rmt-ns10.xml",
    "ibm/ibm_oasis_valid.xml",
    "ibm/ibm_oasis_not-wf.xml",
    "oasis/oasis.xml",
    "sun/sun-valid.xml",
    "sun/sun-not-wf.xml",
    "eduni/errata-4e/errata4e.xml",
]

# The suite distinguishes validity against a DTD from well-formedness.
# "invalid" means well-formed, so a non-validating parser must accept it.
def cases(archive):
    for catalog in CATALOGS:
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
            if b"<!DOCTYPE" in src:
                continue
            accept = test.get("TYPE") != "not-wf"
            if accept:
                decl = re.match(rb"(?:\xef\xbb\xbf)?<\?xml\s+.*?encoding\s*=\s*['\"]([^'\"]+)", src, re.S)
                if decl and decl.group(1).upper() != b"UTF-8":
                    continue
                if src.startswith((b"\xff\xfe", b"\xfe\xff", b"\x00<", b"<\x00")):
                    continue
            yield test.attrib["ID"], accept, src


def run(path):
    if hashlib.sha256(path.read_bytes()).hexdigest() != SHA256:
        raise SystemExit("Expected the original W3C xmlts20130923.tar.gz archive")
    with tarfile.open(path) as archive, TemporaryDirectory() as directory:
        index = []
        for i, (name, accept, src) in enumerate(cases(archive)):
            (pathlib.Path(directory) / str(i)).write_bytes(src)
            index.append(f"{i}\t{name}\t{int(accept)}\n")
        (pathlib.Path(directory) / "index").write_text("".join(index))
        subprocess.run(["mix", "run", "--no-start", "scripts/check_xml_conformance.exs", directory], check=True)


if __name__ == "__main__":
    run(pathlib.Path(sys.argv[1]))
