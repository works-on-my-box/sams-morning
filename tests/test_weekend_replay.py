"""The weekend replay and the honesty check of the screen, from the CSV files only (tests/check_weekend_replay.py):
dataset-monday/ is the replay of dataset/, each replay rule recomputed, the top decision the same on both datasets,
no order made late by the replay. The same checks on whichever dataset the app loaded.
"""
import os

import check_weekend_replay
from test_morning_numbers import DATA


def run(t):
    check_weekend_replay.run(t, os.path.join(DATA, "dataset"))
