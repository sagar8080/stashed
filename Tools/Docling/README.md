# Read a statement with Docling

Use this optional converter when Stashed’s built-in PDF reader misses columns or merges printed lines. Docling runs on your Mac. It recognizes page layout and tables with Heron and TableFormer and can read scanned text with Apple Vision. The result is a `.stashed-extract` file to review alongside the original PDF in Stashed.

**The extract is plaintext.** It can contain names, account details, dates, merchants and amounts. Choose a private local output folder, keep the original PDF for verification, and remove the extract when you finish reviewing it. Stashed’s database encryption applies to records saved inside the app.

## One-time setup with internet access

These commands use Python 3.11 on an Apple silicon Mac. Install Python 3.11 first if `python3.11` is unavailable. Run these commands in Terminal. They create a private environment and model directory in your home Library. Allow roughly 2 GB for installed files, plus temporary download space.

```sh
umask 077
STASHED_TOOLS="$HOME/Library/Application Support/Stashed Docling"
mkdir -p "$STASHED_TOOLS/models" "$STASHED_TOOLS/extracts"
python3.11 -m venv "$STASHED_TOOLS/venv"
"$STASHED_TOOLS/venv/bin/python" -m pip install --only-binary=:all: \
  'docling-slim[convert-core,format-pdf,models-local,cli,feat-ocr-mac]==2.156.0' \
  'opencv-python-headless==4.13.0.92'
```

Fetch the exact public model revisions used by the converter. The two weights total approximately 385 MB. These commands only download model files.

```sh
"$STASHED_TOOLS/venv/bin/hf" download docling-project/docling-layout-heron \
  config.json preprocessor_config.json model.safetensors \
  --revision 8f39ad3c0b4c58e9c2d2c84a38465abf757272d8 \
  --local-dir "$STASHED_TOOLS/models/docling-project--docling-layout-heron"
"$STASHED_TOOLS/venv/bin/hf" download docling-project/docling-models \
  model_artifacts/tableformer/accurate/tm_config.json \
  model_artifacts/tableformer/accurate/tableformer_accurate.safetensors \
  --revision fc0f2d45e2218ea24bce5045f58a389aed16dc23 \
  --local-dir "$STASHED_TOOLS/models/docling-project--docling-models"
```

## Convert PDFs offline

Use the converter revealed by the statement importer, or the copy in this repository’s `Tools/Docling` folder. Replace the quoted script path below if your copy of Stashed is installed elsewhere. The model environment and the extracts stay outside the signed application. You can disconnect the Mac from the network for this step.

```sh
STASHED_TOOLS="$HOME/Library/Application Support/Stashed Docling"
STASHED_CONVERTER="/Applications/Stashed.app/Contents/Resources/Docling/extract_statement.py"
"$STASHED_TOOLS/venv/bin/python" -B "$STASHED_CONVERTER" \
  --models "$STASHED_TOOLS/models" --output-dir "$STASHED_TOOLS/extracts" \
  "/path/to/January.pdf"
```

Add more quoted PDF paths to the same command to process statements sequentially with the same models. Each successful PDF produces an owner-readable, owner-writable extract of the same basename. The converter skips existing output files, continues with later PDFs, and exits with an error if any file failed. Give same-named statements different output folders.

In Stashed, open the original PDF for review and choose its Docling extract. Stashed matches the original PDF’s SHA-256 hash and page count, then shows the recognized entries for review. Check the dates, amounts, signs, destination account and printed closing balance before posting. Editing or re-exporting the PDF changes its hash and requires a new extract.

## If extraction stops

- **Missing models or Python dependencies** — use the Python interpreter inside the environment above and complete both model downloads.
- **Incomplete page or ambiguous table** — the converter stops on partial results, unreadable pages, missing printed numbers and ambiguous merged numeric cells. It can preserve lettering from one small, captionless logo in the page header. Vision checks the logo pixels separately. A graphic containing financial values or appearing in the body requires review of the original PDF or the bank’s CSV, Excel or OFX export.
- **Unsupported input** — select a readable local PDF of at most 64 MiB and 150 pages. For an encrypted PDF, export an unlocked copy locally first.

The converter uses Docling’s standard PDF pipeline with remote services and external plugins disabled. The app imports the local result through its normal file picker. [Docling installation](https://docling-project.github.io/docling/getting_started/installation/) · [Offline model use](https://docling-project.github.io/docling/usage/advanced_options/)
