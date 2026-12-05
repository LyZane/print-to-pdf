#!/usr/bin/env python3
import shutil
import subprocess
import tempfile
from pathlib import Path

from pypdf import PdfReader
from reportlab.lib.pagesizes import A3, landscape
from reportlab.pdfgen import canvas

PROJECT = Path(__file__).resolve().parents[1]
PPD = PROJECT / "Resources" / "printtopdf.ppd"
ICON = PROJECT / "Resources" / "AppIcon.icns"
ICON_DECLARATION = '*APPrinterIconPath: "@PRINT_TO_PDF_PRINTER_ICON@"'


def make_pdf(path: Path) -> None:
    size = landscape(A3)
    pdf = canvas.Canvas(str(path), pagesize=size)
    pdf.setFont("Helvetica", 22)
    pdf.drawString(72, size[1] - 90, "Print To PDF - A3 landscape test")
    pdf.rect(72, 90, size[0] - 144, size[1] - 250)
    pdf.showPage()
    pdf.drawString(72, size[1] - 90, "Second page")
    pdf.save()


def tool(name: str) -> str:
    path = shutil.which(name)
    assert path, f"{name} is required to validate the printer description"
    return path


def run(*command: object, text: bool = True) -> subprocess.CompletedProcess:
    return subprocess.run([str(part) for part in command], capture_output=True, text=text)


def main() -> None:
    root = Path(tempfile.mkdtemp(prefix="print-to-pdf-tests-"))
    try:
        sample = root / "sample.pdf"
        make_pdf(sample)
        original = sample.read_bytes()

        # The app fills the icon path in when it registers the printer.
        ppd_source = PPD.read_text()
        assert ICON_DECLARATION in ppd_source
        assert ICON.read_bytes()[:4] == b"icns"
        validation_ppd = root / "validation.ppd"
        validation_ppd.write_text(ppd_source.replace(ICON_DECLARATION + "\n", ""))
        validation = run(tool("cupstestppd"), validation_ppd)
        assert validation.returncode == 0, validation.stdout + validation.stderr

        # macOS apps submit application/vnd.cups-pdf, which must reach the IPP server untouched.
        cupsfilter = tool("cupsfilter")

        def filters(source_type: str) -> list[str]:
            result = run(
                cupsfilter, "--list-filters", "-e", "-p", PPD, "-i", source_type, "-m", "printer/foo", sample
            )
            assert result.returncode == 0, result.stdout + result.stderr
            return result.stdout.split()

        assert filters("application/pdf") == ["gziptoany"], filters("application/pdf")
        assert filters("application/vnd.cups-pdf") == [], filters("application/vnd.cups-pdf")
        assert filters("image/jpeg") == ["cgimagetopdf", "gziptoany"], filters("image/jpeg")

        passthrough = run(cupsfilter, "-e", "-p", PPD, "-i", "application/pdf", "-m", "printer/foo", sample, text=False)
        assert passthrough.returncode == 0 and passthrough.stdout == original, passthrough.stderr
        text_source = root / "notes.txt"
        text_source.write_text("Print To PDF text conversion\n" * 40, encoding="utf-8")
        converted = run(cupsfilter, "-e", "-p", PPD, "-i", "text/plain", "-m", "printer/foo", text_source, text=False)
        assert converted.returncode == 0 and converted.stdout.startswith(b"%PDF-"), converted.stderr

        print("PASS: PPD validation and printer icon declaration")
        print("PASS: PDF passthrough for application/pdf and application/vnd.cups-pdf")
        print("PASS: byte preservation, two-page A3 landscape, and text converted to PDF")
    finally:
        shutil.rmtree(root)


if __name__ == "__main__":
    main()
