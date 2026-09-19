import argparse
import json
from pathlib import Path
from .service import serve

parser = argparse.ArgumentParser()
parser.add_argument('--config', type=Path, required=True)
args = parser.parse_args()
serve(json.loads(args.config.read_text(encoding='utf-8')))
