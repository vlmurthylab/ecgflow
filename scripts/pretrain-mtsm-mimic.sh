#!/bin/bash
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT"

EXPHOME="${EXPHOME:-$ROOT/experiments}"
DATAROOT="${DATAROOT:-$ROOT/data/mimic-iv-ecg}"
DATANAME=mimic
MODELNAME=mtsm_base_patch50
SCALE="${SCALE:-800k}"

# Pretraining scale (JAMIA 2026 scaling study): the number of training ECGs.
# The subset is taken before the 97.5/2.5 train/val split, so ask for
# N / 0.975 records to get N training ECGs. 800k and full both use every
# MIMIC-IV-ECG record.
case "$SCALE" in
    50k|100k|200k|400k|600k)
        N=$((${SCALE%k} * 1000))
        export ECGFLOW_MIMIC_NUM_RECORDS=$((N * 1000 / 975))
        EXPNAME="${EXPNAME:-${SCALE}_MIMIC_pretrain}"
        ;;
    800k|full)
        unset ECGFLOW_MIMIC_NUM_RECORDS
        EXPNAME="${EXPNAME:-mtsm-p50-d12-h8}"
        ;;
    *)
        echo "Supported scales: 50k 100k 200k 400k 600k 800k full"
        exit 1
        ;;
esac

if [[ -e "$EXPHOME/$DATANAME/$EXPNAME" ]]; then
    echo "Experiment already exists: $EXPHOME/$DATANAME/$EXPNAME"
    exit 1
fi

echo "Scale: $SCALE"
echo "Records: ${ECGFLOW_MIMIC_NUM_RECORDS:-ALL}"
echo "Data: $DATAROOT"
echo "Output: $EXPHOME/$DATANAME/$EXPNAME"

"$ROOT/scripts/train.py" \
    --data-dir "$DATAROOT" \
    --ssl \
    --ssl-mask-ratio 0.6 \
    --dataset "ecgflow/$DATANAME" \
    --no-aug --no-prefetcher \
    --model "$MODELNAME" \
    --model-kwargs img_size=5000 \
    --input-size 1 8 5000 \
    --num-classes -1 \
    --opt adamw --epochs 300 --bce-loss --smoothing 0.01 \
    --sched cosine --lr 1e-3 --lr-k-decay 7 --sched-on-updates \
    --batch-size 384 \
    --workers 12 \
    --checkpoint-hist 3 \
    --output "$EXPHOME/$DATANAME" \
    --experiment "$EXPNAME"
