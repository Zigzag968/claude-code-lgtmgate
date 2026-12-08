"""Lets `python3 -m unittest tests.<module>` run from the plugin root: every test imports `_support` top-level."""

import os
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
