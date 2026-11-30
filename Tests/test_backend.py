#!/usr/bin/env python3
import getpass
import os
from pathlib import Path
import shutil
import subprocess
import tempfile

from pypdf import PdfReader
from reportlab.lib.pagesizes import A3, landscape
from reportlab.pdfgen import canvas

PROJECT = Path(__file__).resolve().parents[1]
BACKEND = PROJECT / "Resources" / "printtopdf"
PPD = PROJECT / "Resources" / "printtopdf.ppd"
ICON = PROJECT / "Resources" / "AppIcon.icns"


def make_pdf(path: Path) -> None:
    size = landscape(A3)
    pdf = canvas.Canvas(str(path), pagesize=size)
    pdf.setFont("Helvetica", 22)
    pdf.drawString(72, size[1] - 90, "Print To PDF - A3 landscape test")
    pdf.rect(72, 90, size[0] - 144, size[1] - 250)
    pdf.showPage()
    pdf.drawString(72, size[1] - 90, "Second page")
    pdf.save()


def main() -> None:
    root = Path(tempfile.mkdtemp(prefix="print-to-pdf-tests-"))
    try:
        sample = root / "sample.pdf"
        spool = root / "spool"
        make_pdf(sample)
        original = sample.read_bytes()

        installer_source = (PROJECT / "Resources" / "install.sh").read_text()
        assert 'PRINTER_LOCATION=${4:-"Save location is configured in the Print To PDF app"}' in installer_source
        assert '    -L "$PRINTER_LOCATION" \\' in installer_source
        assert '    -L "$SPOOL_ROOT" \\' not in installer_source

        icon_declaration = '*APPrinterIconPath: "/Library/Printers/Icons/Print To PDF.icns"'
        ppd_source = PPD.read_text()
        assert icon_declaration in ppd_source
        assert ICON.read_bytes()[:4] == b"icns"
        validation_ppd = root / "validation.ppd"
        validation_ppd.write_text(ppd_source.replace(icon_declaration + "\n", ""))
        validation = subprocess.run(["cupstestppd", str(validation_ppd)], capture_output=True, text=True)
        assert validation.returncode == 0, validation.stdout + validation.stderr
        filters = subprocess.run(
            ["cupsfilter", "--list-filters", "-e", "-p", str(PPD), "-i", "application/pdf", "-m", "printer/foo", str(sample)],
            capture_output=True, text=True,
        )
        assert filters.returncode == 0 and filters.stdout.strip() == "gziptoany", filters.stdout + filters.stderr
        passthrough = subprocess.run(
            ["cupsfilter", "-e", "-p", str(PPD), "-i", "application/pdf", "-m", "printer/foo", str(sample)],
            capture_output=True,
        )
        assert passthrough.returncode == 0 and passthrough.stdout == original

        discovery = subprocess.run([str(BACKEND)], capture_output=True, text=True)
        assert discovery.returncode == 0 and "direct printtopdf:" in discovery.stdout

        env = os.environ.copy()
        env["PRINT_TO_PDF_SPOOL_DIR"] = str(spool)
        file_job = subprocess.run(
            [str(BACKEND), "201", getpass.getuser(), '图纸:A/B "北楼"', "1", "", str(sample)],
            env=env, capture_output=True, text=True,
        )
        assert file_job.returncode == 0, file_job.stderr
        files = list(spool.glob("*.pdf"))
        assert len(files) == 1 and files[0].read_bytes() == original
        assert "图纸_A_B _北楼_" in files[0].name
        reader = PdfReader(str(files[0]))
        assert len(reader.pages) == 2
        assert float(reader.pages[0].mediabox.width) > float(reader.pages[0].mediabox.height)
        success_diagnostics = list(spool.glob(".printtopdf-diagnostic-201-*.log"))
        assert len(success_diagnostics) == 1
        success_diagnostic = success_diagnostics[0].read_text()
        assert "result=success" in success_diagnostic
        assert "stage=complete" in success_diagnostic
        assert "input_source=file" in success_diagnostic
        assert f"pdf_bytes={len(original)}" in success_diagnostic
        assert "北楼" not in success_diagnostic and str(sample) not in success_diagnostic

        stdin_job = subprocess.run(
            [str(BACKEND), "202", getpass.getuser(), "stdin", "1", ""],
            input=original, env=env, capture_output=True,
        )
        assert stdin_job.returncode == 0, stdin_job.stderr.decode("utf-8", "replace")

        empty_title = subprocess.run(
            [str(BACKEND), "203", getpass.getuser(), "", "1", ""],
            input=original, env=env, capture_output=True,
        )
        assert empty_title.returncode == 0
        assert any("Document (203).pdf" in p.name for p in spool.glob("*.pdf"))

        invalid = subprocess.run(
            [str(BACKEND), "204", getpass.getuser(), "invalid", "1", ""],
            input=b"%!PS-Adobe-3.0\n", env=env, capture_output=True,
        )
        assert invalid.returncode != 0
        assert len(list(spool.glob("*.pdf"))) == 3
        assert not list(spool.glob(".printtopdf-204-*"))
        failure_diagnostics = list(spool.glob(".printtopdf-diagnostic-204-*.log"))
        assert len(failure_diagnostics) == 1
        failure_diagnostic = failure_diagnostics[0].read_text()
        assert "result=failure" in failure_diagnostic
        assert "stage=validate_pdf" in failure_diagnostic
        assert "input_source=stdin" in failure_diagnostic
        assert "job_title" not in failure_diagnostic and "invalid\n" not in failure_diagnostic

        # Exercise the default per-user handoff path without touching the real spool.
        shared_spool = root / "shared-user-spool"
        shared_backend = root / "printtopdf-shared"
        source = BACKEND.read_text().replace(
            'output_dir="/Users/Shared/Print To PDF/$print_user"',
            f'output_dir="{shared_spool}"',
        )
        assert source != BACKEND.read_text()
        shared_backend.write_text(source)
        shared_backend.chmod(0o755)
        shared_env = os.environ.copy()
        shared_env.pop("PRINT_TO_PDF_SPOOL_DIR", None)
        shared = subprocess.run(
            [str(shared_backend), "205", getpass.getuser(), "shared", "1", ""],
            input=original, env=shared_env, capture_output=True,
        )
        assert shared.returncode == 0, shared.stderr.decode("utf-8", "replace")
        assert len(list(shared_spool.glob("*.pdf"))) == 1

        print("PASS: PPD validation and PDF passthrough")
        print("PASS: CUPS discovery, file input, and standard input")
        print("PASS: per-user shared handoff and secure temporary files")
        print("PASS: byte preservation, two-page A3 landscape, and filename safety")
        print("PASS: non-PDF rejection")
    finally:
        shutil.rmtree(root)


if __name__ == "__main__":
    main()
