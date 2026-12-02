#!/usr/bin/env python3
"""Convert local statement PDFs to source-bound Stashed extracts with offline Docling."""
import argparse
import hashlib
import io
import json
import logging
import os
import re
import stat
import sys
import tempfile
from bisect import bisect_left, bisect_right
from collections import Counter
from contextlib import closing
from pathlib import Path

PDF_LIMIT = 64 * 1024 * 1024
EXTRACT_LIMIT = 16 * 1024 * 1024
SUFFIX = ".stashed-extract"


class ExtractionError(Exception):
    pass


def create_converter(models):
    # Set before importing the document and model libraries. Model installation is a separate command.
    os.environ.update(HF_HUB_OFFLINE="1", TRANSFORMERS_OFFLINE="1", HF_HUB_DISABLE_TELEMETRY="1",
                      HF_HUB_DISABLE_PROGRESS_BARS="1", DO_NOT_TRACK="1")
    required = ["docling-project--docling-layout-heron/model.safetensors",
                "docling-project--docling-layout-heron/config.json",
                "docling-project--docling-layout-heron/preprocessor_config.json",
                "docling-project--docling-models/model_artifacts/tableformer/accurate/tm_config.json",
                "docling-project--docling-models/model_artifacts/tableformer/accurate/tableformer_accurate.safetensors"]
    if not all((models / name).is_file() for name in required):
        raise ExtractionError("Missing local models. Complete the guide’s model setup and check --models.")
    try:
        from docling.datamodel.accelerator_options import AcceleratorDevice, AcceleratorOptions
        from docling.datamodel.base_models import InputFormat
        from docling.datamodel.pipeline_options import OcrMacOptions, PdfPipelineOptions
        from docling.datamodel.settings import DebugSettings, settings
        from docling.document_converter import DocumentConverter, PdfFormatOption
    except ImportError as error:
        raise ExtractionError("Use the guide’s Python environment with Docling and its PDF dependencies.") from error
    # Even if a developer has Docling debug overrides, never persist page images or layout traces.
    settings.debug = DebugSettings()
    options = PdfPipelineOptions(
        artifacts_path=models, enable_remote_services=False, allow_external_plugins=False,
        do_table_structure=True, do_ocr=True, ocr_options=OcrMacOptions(lang=["en-US"]),
        generate_parsed_pages=True, document_timeout=900,
        accelerator_options=AcceleratorOptions(device=AcceleratorDevice.CPU, num_threads=4))
    return DocumentConverter(allowed_formats=[InputFormat.PDF], format_options={
        InputFormat.PDF: PdfFormatOption(pipeline_options=options)})


def read_pdf(path):
    if path.suffix.lower() != ".pdf":
        raise ExtractionError("Choose a local .pdf file.")
    with os.fdopen(os.open(path, os.O_RDONLY | os.O_NONBLOCK), "rb") as source:
        info = os.fstat(source.fileno())
        if not stat.S_ISREG(info.st_mode) or not 0 < info.st_size <= PDF_LIMIT:
            raise ExtractionError("Choose a regular PDF of at most 64 MiB.")
        data = source.read(PDF_LIMIT + 1)
    if len(data) > PDF_LIMIT or b"%PDF-" not in data[:1024]:
        raise ExtractionError("The file exceeds 64 MiB or has no PDF header.")
    return data


def number_tokens(text):
    # Compare multiplicities too: two equal amounts printed twice must survive extraction twice.
    return Counter(re.findall(r"[0-9]+", text))


class PageLines:
    """Recover printed breaks only if the cell text agrees with Docling's assembled paragraph."""
    def __init__(self, page):
        self.width = page.size.width
        self.height = page.size.height
        self.numbers = Counter()
        entries = []
        for cell in page.cells:
            box = cell.rect.to_bounding_box().to_top_left_origin(self.height)
            entries.append(((box.t + box.b) / 2, box.l, (box.l + box.r) / 2, box.b - box.t, cell.text))
            self.numbers.update(number_tokens(cell.text))
        self.entries = sorted(entries)
        self.centers = [entry[0] for entry in self.entries]

    def text_in(self, bounds):
        box = bounds.to_top_left_origin(self.height)
        rows = []
        for y, left, middle, height, value in self.entries[bisect_left(self.centers, box.t):bisect_right(self.centers, box.b)]:
            if not box.l <= middle <= box.r or not value.strip():
                continue
            if not rows or abs(rows[-1][0] - y) > max(1.0, height * 0.35):
                rows.append((y, []))
            rows[-1][1].append((left, value))
        lines = [" ".join(value for _, value in sorted(parts)) for _, parts in rows]
        return "\n".join(lines)

    def restore(self, text, bounds):
        restored = self.text_in(bounds)
        return restored if "".join(restored.split()) == "".join(text.split()) else text


def header_logo_text(item, pdf_page, source):
    """Read one small, captionless header mark. All other pictures require native review."""
    import Vision
    import objc

    width, height = pdf_page.get_size()
    bbox = item.prov[0].bbox.to_top_left_origin(source.height)
    if (item.captions or abs(height - source.height) > 1 or abs(width - source.width) > 1 or not 0 <= bbox.l < bbox.r <= width
            or not 0 <= bbox.t < bbox.b <= min(108, height * 0.16)
            or bbox.width > min(180, width * 0.30) or bbox.height > min(55, height * 0.08)
            or bbox.width * bbox.height > width * height * 0.015):
        raise ExtractionError("A graphic extends beyond a small statement-header logo. Review the original PDF or CSV.")
    # Verify the actual pixels, including graphics whose text was skipped by Docling.
    crop = (bbox.l, height - bbox.b, width - bbox.r, bbox.t)
    with closing(pdf_page.render(scale=3, crop=crop)) as bitmap, io.BytesIO() as image:
        bitmap.to_pil().save(image, format="PNG")
        with objc.autorelease_pool():
            request = Vision.VNRecognizeTextRequest.alloc().init()
            request.setRecognitionLevel_(Vision.VNRequestTextRecognitionLevelAccurate)
            request.setUsesLanguageCorrection_(False)
            request.setRecognitionLanguages_(["en-US"])
            handler = Vision.VNImageRequestHandler.alloc().initWithData_options_(image.getvalue(), None)
            success, error = handler.performRequests_error_([request], None)
            if not success or error is not None:
                raise ExtractionError("Vision could not verify the header graphic. Review the original PDF or CSV.")
            labels = []
            for result in request.results():
                candidate = result.topCandidates_(1)
                if not candidate or candidate[0].confidence() < 0.70:
                    raise ExtractionError("A header graphic contains uncertain text. Review the original PDF or CSV.")
                labels.append(str(candidate[0].string()))
    recognized = "\n".join(labels)
    printed = source.text_in(item.prov[0].bbox)
    if (re.search(r"[\d$€£¥%]|\b(?:balances?|amount|totals?|due|payment|interest)\b",
                  printed + "\n" + recognized, re.I) or len(recognized) > 80):
        raise ExtractionError("A header graphic may contain a financial value. Review the original PDF or CSV.")
    known_words = Counter(re.findall(r"\w+", printed.casefold()))
    seen_words = Counter(re.findall(r"\w+", recognized.casefold()))
    if known_words - seen_words:
        raise ExtractionError("The header graphic’s text disagrees with the PDF cells. Review the original PDF or CSV.")
    return recognized


def table_rows(data):
    if data.num_rows == 0 or data.num_cols == 0:
        raise ExtractionError("Docling detected a table but could not read its rows and columns. Try the original PDF or CSV.")
    if not 0 < data.num_rows <= 5000 or not 0 < data.num_cols <= 128 or data.num_rows * data.num_cols > 250_000:
        raise ExtractionError("A recognized table exceeds Stashed’s review limits.")
    rows = [[""] * data.num_cols for _ in range(data.num_rows)]
    occupied = set()
    for cell in data.table_cells:
        first_row, last_row = cell.start_row_offset_idx, cell.end_row_offset_idx
        first_col, last_col = cell.start_col_offset_idx, cell.end_col_offset_idx
        if not (0 <= first_row < last_row <= data.num_rows and 0 <= first_col < last_col <= data.num_cols):
            raise ExtractionError("A table cell lies outside its recognized grid.")
        if (last_row - first_row > 1 or last_col - first_col > 1) and number_tokens(cell.text):
            raise ExtractionError("A numeric cell spans multiple rows or columns. Review the native PDF or use CSV.")
        for row in range(first_row, last_row):
            for column in range(first_col, last_col):
                if (row, column) in occupied:
                    raise ExtractionError("Overlapping table cells make their values ambiguous.")
                occupied.add((row, column))
        rows[first_row][first_col] = cell.text
    return rows


def export_result(result, digest, pdf):
    from docling.datamodel.base_models import ConversionStatus
    from docling_core.types.doc import ContentLayer, PictureItem, TableItem, TextItem

    count = result.input.page_count
    if result.status != ConversionStatus.SUCCESS or result.errors or not 1 <= count <= 150:
        raise ExtractionError("Docling could not fully convert every page. Check the PDF and local model setup.")
    expected = set(range(1, count + 1))
    if len(pdf) != count or set(result.document.pages) != expected or {p.page_no for p in result.pages} != expected:
        raise ExtractionError("The recognized pages differ from the original PDF. Try the original PDF or CSV.")
    sources = {}
    for page in result.pages:
        if page.parsed_page is None or page.size is None or len(page.cells) > 30_000:
            raise ExtractionError(f"Page {page.page_no} has missing or excessive text geometry.")
        sources[page.page_no] = PageLines(page)

    pages = [{"number": n, "blocks": []} for n in range(1, count + 1)]
    lines, observed = Counter(), {n: Counter() for n in expected}
    total_cells = total_bytes = 0
    header_logos = set()
    layers = {ContentLayer.BODY, ContentLayer.FURNITURE}
    for item, _ in result.document.iterate_items(included_content_layers=layers):
        if len(item.prov) != 1 or item.prov[0].page_no not in expected:
            raise ExtractionError("A recognized item has ambiguous page placement. Try the native PDF or CSV.")
        prov = item.prov[0]
        n = prov.page_no
        if isinstance(item, TableItem):
            rows = table_rows(item.data)
            total_cells += len(rows) * len(rows[0])
            block = {"type": "table", "rows": rows}
            printed = [" ".join(row) for row in rows]
        elif isinstance(item, (TextItem, PictureItem)):
            if isinstance(item, PictureItem):
                if n in header_logos:
                    raise ExtractionError(f"Page {n} has multiple graphics. Review the original PDF or CSV.")
                with closing(pdf[n - 1]) as pdf_page:
                    text = header_logo_text(item, pdf_page, sources[n])
                header_logos.add(n)
            else:
                text = sources[n].restore(item.text, prov.bbox)
            if not text.strip():
                continue
            if len(text.encode()) > 128 * 1024:
                raise ExtractionError(f"Page {n} contains an oversized text block.")
            block = {"type": "text", "text": text}
            printed = text.splitlines()
        else:
            raise ExtractionError(f"Page {n} contains a graphic or structure that the extract cannot represent. Try the native PDF or CSV.")
        blocks = pages[n - 1]["blocks"]
        for line in printed:
            size = len(line.encode())
            if size > 8192:
                raise ExtractionError(f"A line on page {n} exceeds the review limit.")
            total_bytes += size
            observed[n].update(number_tokens(line))
        lines[n] += len(printed)
        if len(blocks) >= 5000 or lines[n] > 5000 or total_cells > 250_000 or total_bytes > 8 * 1024 * 1024:
            raise ExtractionError("The recognized content exceeds Stashed’s review limits.")
        blocks.append(block)
    for page in pages:
        n = page["number"]
        if not page["blocks"] or not sources[n].entries:
            raise ExtractionError(f"Page {n} has no verified readable content.")
        if observed[n] != sources[n].numbers:
            raise ExtractionError(f"Recognized numbers on page {n} disagree with the printed text cells. Use native review or CSV.")
    return {"schemaVersion": 1, "sourceSHA256": digest, "pageCount": count, "status": "success", "pages": pages}


def convert_one(converter, source, target):
    import pypdfium2
    from docling.datamodel.base_models import DocumentStream

    if target.exists():
        raise ExtractionError("The extract already exists. Choose another output location or remove the older copy.")
    data = read_pdf(source)
    # The very same bounded byte string is hashed and converted. No path or URL reaches Docling.
    result = converter.convert(DocumentStream(name="statement.pdf", stream=io.BytesIO(data)),
                               raises_on_error=False, max_file_size=PDF_LIMIT, max_num_pages=150)
    with pypdfium2.PdfDocument(data) as pdf:
        payload = export_result(result, hashlib.sha256(data).hexdigest(), pdf)
    encoded = json.dumps(payload, ensure_ascii=False, separators=(",", ":")).encode()
    if len(encoded) > EXTRACT_LIMIT:
        raise ExtractionError("The extracted file exceeds 16 MiB.")
    # Publish a complete owner-only file without replacing any preexisting file or symlink.
    with tempfile.NamedTemporaryFile(dir=target.parent, prefix=".stashed-", delete=False) as staged:
        try:
            staged.write(encoded)
            staged.flush()
            os.fsync(staged.fileno())
            os.link(staged.name, target)
        finally:
            os.unlink(staged.name)


def choose_paths():
    from AppKit import NSApplication, NSApplicationActivationPolicyAccessory, NSModalResponseOK, NSOpenPanel
    import objc

    app = NSApplication.sharedApplication()
    app.setActivationPolicy_(NSApplicationActivationPolicyAccessory)
    app.activateIgnoringOtherApps_(True)
    files = NSOpenPanel.openPanel()
    files.setTitle_("Choose statement PDFs")
    files.setPrompt_("Choose PDFs")
    files.setCanChooseFiles_(True)
    files.setCanChooseDirectories_(False)
    files.setAllowsMultipleSelection_(True)
    files.setAllowedContentTypes_([objc.lookUpClass("UTType").typeWithIdentifier_("com.adobe.pdf")])
    if files.runModal() != NSModalResponseOK:
        return None
    pdfs = [Path(url.path()) for url in files.URLs()]
    destination = NSOpenPanel.openPanel()
    destination.setTitle_("Save plaintext Stashed extracts")
    destination.setMessage_("Choose a private local folder for the extracted statement text and transactions.")
    destination.setPrompt_("Save extracts here")
    destination.setCanChooseFiles_(False)
    destination.setCanChooseDirectories_(True)
    destination.setAllowsMultipleSelection_(False)
    destination.setCanCreateDirectories_(True)
    if destination.runModal() != NSModalResponseOK:
        return None
    return pdfs, Path(destination.URL().path())


def main():
    args = argparse.ArgumentParser(description=__doc__)
    args.add_argument("--models", type=Path, required=True, help="Directory containing the two preinstalled Docling models")
    args.add_argument("--output-dir", type=Path, help="Existing directory for plaintext extracts (default: next to each PDF)")
    args.add_argument("--choose", action="store_true", help="Choose PDFs and an output folder in native macOS dialogs")
    args.add_argument("pdf", type=Path, nargs="*", help="Local PDF files; processed one at a time")
    options = args.parse_args()
    if options.choose:
        if options.pdf or options.output_dir:
            args.error("Use --choose on its own, or supply PDF paths and an optional output directory.")
        try:
            chosen = choose_paths()
        except ImportError:
            print("The Finder chooser needs PyObjC. Complete the guide’s Python setup.", file=sys.stderr)
            return 1
        if chosen is None:
            return 0
        options.pdf, options.output_dir = chosen
    elif not options.pdf:
        args.error("Choose at least one PDF or use --choose.")
    if options.output_dir and not options.output_dir.is_dir():
        args.error("Choose an existing output directory.")
    # Third-party debug logs can include recognized source text.
    logging.disable(logging.CRITICAL)
    try:
        converter = create_converter(options.models.expanduser().resolve())
    except (ExtractionError, OSError) as error:
        print(error, file=sys.stderr)
        return 1
    failed = False
    for source in options.pdf:
        target = (options.output_dir or source.parent) / source.with_suffix(SUFFIX).name
        try:
            convert_one(converter, source, target)
            print(f"Saved {target}")
        except (ExtractionError, OSError) as error:
            print(f"{source.name}: {error}", file=sys.stderr)
            failed = True
        except Exception:
            print(f"{source.name}: Local conversion failed. Check the model setup or try the original PDF or bank CSV.", file=sys.stderr)
            failed = True
    return int(failed)


if __name__ == "__main__":
    sys.exit(main())
