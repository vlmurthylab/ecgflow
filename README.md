# ECGFlow

> A foundation model for ECG-based assessment of cardiac and coronary
  function

This repository contains code used in the study:

```
Moody JB, Poitrasson-Riviere A, Renaud JM, et al., A foundation
transformer model with self-supervised learning for ECG-based
assessment of cardiac and coronary function.
2025;2023.10.25.23297552.
```

(Preprint available from
[medRxiv](https://www.medrxiv.org/content/10.1101/2023.10.25.23297552v3))

The model architecture is a vanilla [Vision
Transformer](https://arxiv.org/abs/2010.11929) adapted to accept ECG
waveforms as input (1dViT).
Our implementation uses code based on [Python Image Models
v0.9.14dev0](https://github.com/huggingface/pytorch-image-models) with
additions to support ECG data and self-supervised learning (SSL).
Our modified Pytorch Image Models can be found
[here](https://github.com/vlmurthylab/pytorch-image-models-ecgflow).
Note that use of ECG data input with models other than Vision Transformer has not been fully tested and may not work.

ECGFlow uses an SSL implementation based on code from
(https://github.com/facebookresearch/mae).
During SSL pretraining we use an asymmetric encoder/decoder
architecture as described in the paper [Masked autoencoders are
scalable vision learners](https://arxiv.org/abs/2111.06377).
After pretraining the decoder is discarded and the encoder is
fine-tuned for downstream tasks.

As a demonstration, we provide scripts to pretrain the 1dViT with the
publicly available [MIMIC-IV-ECG
dataset](https://physionet.org/content/mimic-iv-ecg/1.0/).

This model is then fine-tuned for three ECG auto-interpretation tasks
using the publicly available [PTB-XL dataset](https://physionet.org/content/ptb-xl/1.0.3/)
 and [PTB-XL benchmarks](https://www.nature.com/articles/s41597-020-0495-6).

# Lab safeguards

This repository uses the lab's shared safeguards (from the lab's project template):
the lab core `.gitignore` (this repository's own rules are in its **This repository**
section), a PHI check that runs on every commit and on GitHub, and the rules for AI
assistants in [`AGENTS.md`](AGENTS.md). Turn the check on once in each clone:

```bash
git config core.hooksPath hooks
```

The check refuses data files, model weights, training runs (`experiments/`), secrets and
text that looks like PHI. The PTB-XL results notebook is allowed with its outputs by exact
path in `phi-guard.conf`; any other notebook is committed with outputs cleared.

# Installation

 1. Clone this repo
 ```
$ git clone https://github.com/vlmurthylab/ecgflow
```

 3. Clone our modified python-image-models-ecgflow repo
    (ensure both repos are located in a common parent directory) 
 ```
$ git clone https://github.com/vlmurthylab/pytorch-image-models-ecgflow
```

 4. Install the astral `uv` tool
 ```
$ curl -LsSF https://astral.sh/uv/install.sh | sh
```

 5. Create and populate the local python virtual environment
 ```
$ cd ecgflow
$ uv sync
 ```

# Usage

## Directory structure

 The provided scripts use the following directory structure:

 - Root workspace :: ~/ecgflow
   - Data directories ::
     - MIMIC-IV-ECG :: ~/ecgflow/data/mimic-iv-ecg
     - PTB-XL :: ~/ecgflow/data/ptb-xl
   - Output directories ::
     - SSL-pretrained model :: ~/ecgflow/experiments/mimic/mtsm-p50-d12-h8
     - Fine-tuned SSL model ::
       - ~/ecgflow/experiments/ptbxl_diag/mvtst-p50-d12-h8.mimic-1
       - ~/ecgflow/experiments/ptbxl_rhythm/mvtst-p50-d12-h8.mimic-1
       - ~/ecgflow/experiments/ptbxl_form/mvtst-p50-d12-h8.mimic-1
     - De novo supervised learning model ::
       - ~/ecgflow/experiments/ptbxl_diag/mvtst-p50-d12-h8-1
       - ~/ecgflow/experiments/ptbxl_rhythm/mvtst-p50-d12-h8-1
       - ~/ecgflow/experiments/ptbxl_form/mvtst-p50-d12-h8-1

The Data directories must be created and populated with data before
running the provided scripts.
The Output directories are created automatically.

## Running the scripts

Use the `uv` tool within the top-level `ecgflow` directory to run the scripts.

### SSL pretraining

```
$ cd ecgflow
$ uv run scripts/pretrain-mtsm-mimic.sh
```

### Supervised fine-tuning

```
$ cd ecgflow
$ uv run scripts/fine-tune-mvtst-ptbxl_diag1d.sh
$ uv run scripts/fine-tune-mvtst-ptbxl_rhythm1d.sh
$ uv run scripts/fine-tune-mvtst-ptbxl_form1d.sh
```

### De novo supervised training

```
$ cd ecgflow
$ uv run scripts/train-mvtst-ptbxl_diag1d.sh
$ uv run scripts/train-mvtst-ptbxl_rhythm1d.sh
$ uv run scripts/train-mvtst-ptbxl_form1d.sh
```

## Pretraining-scale study (JAMIA 2026)

Code for: Sriram R, Nenadic I, et al. Scaling ECG foundation models and
identifying a threshold for effective representation learning. *J Am Med
Inform Assoc.* 2026. https://doi.org/10.1093/jamia/ocag213

### Pretraining at a given scale

`SCALE` sets the number of MIMIC-IV-ECG training ECGs: `50k`, `100k`,
`200k`, `400k`, `600k`, `800k` or `full` (the default, `800k`, and `full` both
use every record). The subset is the first records in sorted order, so it is
the same on every run.

```
$ SCALE=200k uv run scripts/pretrain-mtsm-mimic.sh
```

### PTB-XL fine-tuning

The JAMIA PTB-XL runs fine-tuned from `model_best.pth.tar`.
To reproduce these runs, make local copies of the corresponding
PTB-XL fine-tuning scripts, select the desired pretraining experiment
using `PRETRAINED_EXP`, and replace `last.safetensors` with
`model_best.pth.tar` in the `--pretrained-path` argument.
The distributed scripts retain `last.safetensors` as their default
to preserve reproduction of the NEJM AI study.

### EchoNext structural heart disease

Download [EchoNext](https://physionet.org/content/echonext/) from PhysioNet
(restricted access; sign its data use agreement) and put
`EchoNext_{train,val,test}_waveforms.npy` and `echonext_metadata_100k.csv` in
`data/echonext/`. The loader reads each raw 12-lead ECG and resamples it
from 250 to 500 Hz using `scipy.signal.resample_poly` (up=2, down=1).
It then retains leads I, II and V1-V6 and normalizes them once using
the fixed EchoNext constants. Unnormalized 5000-sample ECGs skip
resampling.
The 12 binary labels are listed in `ECHONEXT_LABELS` in
`ecgflow/data.py`. EchoNext needs a version of
[pytorch-image-models-ecgflow](https://github.com/vlmurthylab/pytorch-image-models-ecgflow)
that lists `echonext` among its ECGFlow datasets.

```
# Fine-tune an SSL-pretrained encoder (top 4 blocks and head)
$ SEED=42 MODE=pretrained PRETRAINED_PATH=experiments/mimic/mtsm-p50-d12-h8/model_best.pth.tar \
    uv run scripts/fine-tune-mvtst-echonext1d.sh

# Non-pretrained control (all layers trained from random weights)
$ SEED=42 MODE=scratch uv run scripts/fine-tune-mvtst-echonext1d.sh
```

The script selects the checkpoint with the best validation AUROC, then writes
per-label and macro AUROC and average precision on the test split to the
experiment folder under `experiments/echonext/`. That folder also gets
per-ECG test predictions; like everything under `experiments/`, it stays out of
git. `DATAROOT` and `EXPHOME` override the data and output folders.

To check the EchoNext loader without the data:
`uv run python tests/test_echonext.py`.

# Pretrained models

The following pytorch pretrained models used in our paper are
available:

 - [SSL-pretrained checkpoint](https://huggingface.co/vlmurthylab/1dvit_base_patch50_5000.ssl_mimic)
   
 - The SSL-pretrained model fine-tuned for three multi-label tasks
   (see [PTB-XL, a large publicly available electrocardiography
   dataset](https://www.nature.com/articles/s41597-020-0495-6) and
   [Deep learning for ECG analysis: benchmarks and insights from
   PTB-XL](https://arxiv.org/abs/2004.13701)):

   - [Prediction of Diagnostic labels (SSL)](https://huggingface.co/vlmurthylab/1dvit_base_patch50_5000.ssl_mimic_ft_ptbxl-diag)

   - [Prediction of Rhythm labels (SSL)](https://huggingface.co/vlmurthylab/1dvit_base_patch50_5000.ssl_mimic_ft_ptbxl-rhythm)

   - [Prediction of Form labels (SSL)](https://huggingface.co/vlmurthylab/1dvit_base_patch50_5000.ssl_mimic_ft_ptbxl-form)

 - The same 1dViT architecture trained de novo from random initialization for the same three multi-label tasks:
 
   - [Prediction of Diagnostic labels (de novo)](https://huggingface.co/vlmurthylab/1dvit_base_patch50_5000.ptbxl-diag)

   - [Prediction of Rhythm labels (de novo)](https://huggingface.co/vlmurthylab/1dvit_base_patch50_5000.ptbxl-rhythm)

   - [Prediction of Form labels (de novo)](https://huggingface.co/vlmurthylab/1dvit_base_patch50_5000.ptbxl-form)
