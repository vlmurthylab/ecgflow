"""Check the EchoNext loader on synthetic stand-in data (no download needed).

Run from the repository root:  uv run python tests/test_echonext.py

The stand-in files copy the layout of the public EchoNext release (random
numbers only, never derived from real ECGs): EchoNext_{split}_waveforms.npy of
shape (N, 1, 2500, 12) at 250 Hz, and echonext_metadata_100k.csv with
ecg_key, split and the 12 label columns.
"""
import sys
import tempfile
from pathlib import Path

import numpy as np
import pandas as pd
from scipy.signal import resample_poly

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
from ecgflow.data import (ECHONEXT_LABELS, ECHONEXT_METADATA_FILE,  # noqa: E402
                          ECHONEXT_8CHANNEL_MEAN, ECHONEXT_8CHANNEL_SD)
from ecgflow.datasets import dataset_factory  # noqa: E402

SPLITS = dict(train=6, val=4, test=4)


def make_stand_in(root, n_samples=2500):
    """Write synthetic EchoNext-shaped files to `root`."""
    rng = np.random.default_rng(0)
    rows = []
    for split, n in SPLITS.items():
        wf = rng.normal(size=(n, 1, n_samples, 12)).astype(np.float32)
        np.save(root / f'EchoNext_{split}_waveforms.npy', wf)
        y = rng.integers(0, 2, size=(n, len(ECHONEXT_LABELS)))
        for i in range(n):
            rows.append(dict(ecg_key=f'synthetic_{split}_{i}', split=split,
                             **dict(zip(ECHONEXT_LABELS, y[i]))))
    pd.DataFrame(rows).to_csv(root / ECHONEXT_METADATA_FILE, index=False)


def main():
    with tempfile.TemporaryDirectory() as tmp:
        root = Path(tmp)
        make_stand_in(root)
        mean = ECHONEXT_8CHANNEL_MEAN['rest']
        sd = ECHONEXT_8CHANNEL_SD['rest']
        for split, n in SPLITS.items():
            ds = dataset_factory('echonext', data_dir=root, use_split=split,
                                 trim_channels=True)
            assert len(ds) == n
            item = ds[1]
            assert tuple(item['X'].shape) == (8, 5000), item['X'].shape
            assert tuple(item['label'].shape) == (12,)
            # Compare against the original offline batch preprocessing.
            path = root / f'EchoNext_{split}_waveforms.npy'
            raw = np.load(path)

            batch = resample_poly(
                raw, up=2, down=1, axis=2
            ).astype(np.float32)

            assert batch.shape == (n, 1, 5000, 12)

            leads = batch[:, 0].transpose(0, 2, 1)
            leads = leads[:, [0, 1, 6, 7, 8, 9, 10, 11]]

            assert mean == 0.0013348379
            assert sd == 0.9526673573

            expected = (leads - mean) / sd

            actual = np.stack([
                ds[i]['X'].numpy() for i in range(n)
            ])

            assert actual.shape == (n, 8, 5000)
            assert actual.dtype == np.float32
            assert np.isfinite(actual).all()

            np.testing.assert_allclose(
                actual, expected, rtol=1e-6, atol=1e-6
            )

            print(
                f'{split}: raw preprocessing PASS, '
                f'max difference={np.max(np.abs(actual - expected)):.10g}'
            )

            # Already-resampled files must skip resampling.
            del ds
            np.save(path, batch)

            cached = dataset_factory(
                'echonext',
                data_dir=root,
                use_split=split,
                trim_channels=True
            )

            cached_x = np.stack([
                cached[i]['X'].numpy() for i in range(n)
            ])

            np.testing.assert_array_equal(cached_x, actual)

            print(f'{split}: cached waveform equivalence PASS')
            del cached

        # 12-lead input is refused rather than silently mis-scaled.
        try:
            dataset_factory('echonext', data_dir=root, use_split='train',
                            trim_channels=False)
        except ValueError:
            pass
        else:
            raise AssertionError('12-lead EchoNext input was not refused')
    print('EchoNext loader checks passed')


if __name__ == '__main__':
    main()
