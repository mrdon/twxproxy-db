import sys
from pathlib import Path

# make `import tnclient` etc. work regardless of pytest rootdir/import mode
sys.path.insert(0, str(Path(__file__).resolve().parent))
