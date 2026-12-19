#!/bin/bash
# EchoNext structural heart disease (12 labels): fine-tune the SSL-pretrained
# encoder (MODE=pretrained, top 4 blocks + head) or train from random weights
# (MODE=scratch, all layers), then evaluate the best-validation-AUROC
# checkpoint on the held-out test split.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"

cd "$ROOT"

PYTHON="${PYTHON:-$ROOT/.venv/bin/python}"

EXPHOME="${EXPHOME:-$ROOT/experiments}"
DATAROOT="${DATAROOT:-$ROOT/data/echonext}"
DATANAME=echonext

MODELNAME=mvtst_base_patch50
SEED="${SEED:?Please specify a training seed}"
WORKERS="${WORKERS:-8}"
BATCH_SIZE="${BATCH_SIZE:-256}"

MODE="${MODE:-pretrained}"
PRETRAINED_PATH="${PRETRAINED_PATH:-$EXPHOME/mimic/mtsm-p50-d12-h8/model_best.pth.tar}"

EXPNAME="${EXPNAME:-mvtst-p50-d12-h8.${MODE}-echonext-$(date +%Y%m%d_%H%M%S)}"
OUTDIR="$EXPHOME/$DATANAME"
EXPDIR="$OUTDIR/$EXPNAME"

export PYTHONPATH="$ROOT${PYTHONPATH:+:$PYTHONPATH}"

if [[ -e "$EXPDIR" ]]; then
    echo "ERROR: Experiment already exists: $EXPDIR"
    exit 1
fi

PRETRAIN_ARGS=()

case "$MODE" in
    pretrained)
        test -f "$PRETRAINED_PATH" || { echo "ERROR: no checkpoint at $PRETRAINED_PATH"; exit 1; }
        PRETRAIN_ARGS=(
            --pretrained
            --pretrained-path "$PRETRAINED_PATH"
            --ft-top 4
        )
        ;;
    scratch)
        ;;
    *)
        echo "Invalid MODE: $MODE"
        exit 1
        ;;
esac

mkdir -p "$OUTDIR"

echo "===== ECHONEXT CONFIGURATION ====="
echo "Mode: $MODE"
echo "Experiment: $EXPNAME"
echo "Data: $DATAROOT"
echo "Output: $EXPDIR"
echo "Python: $PYTHON"

echo "===== TRAINING ====="

"$PYTHON" "$SCRIPT_DIR/train.py" \
    --seed "$SEED" \
    --data-dir "$DATAROOT" \
    --early-stop 10 \
    "${PRETRAIN_ARGS[@]}" \
    --dataset "ecgflow/$DATANAME" \
    --train-split train \
    --val-split val \
    --no-aug \
    --no-prefetcher \
    --model "$MODELNAME" \
    --model-kwargs img_size=5000 \
    --input-size 1 8 5000 \
    --num-classes 12 \
    --warmup-epochs 5 \
    --opt adamw \
    --epochs 100 \
    --bce-loss \
    --smoothing 0.001 \
    --sched cosine \
    --lr 5e-5 \
    --lr-k-decay 1 \
    --sched-on-updates \
    --weight-decay 0 \
    --batch-size "$BATCH_SIZE" \
    --eval-metric AUROC \
    --workers "$WORKERS" \
    --checkpoint-hist 3 \
    --output "$OUTDIR" \
    --experiment "$EXPNAME"

BEST_CKPT="$EXPDIR/model_best.pth.tar"

test -f "$BEST_CKPT"

echo "===== HELD-OUT TEST EVALUATION ====="

"$PYTHON" "$SCRIPT_DIR/evaluate_echonext.py" \
    --data-root "$DATAROOT" \
    --checkpoint "$BEST_CKPT" \
    --output "$EXPDIR" \
    --model "$MODELNAME" \
    --batch-size "$BATCH_SIZE" \
    --workers "$WORKERS"

echo "===== PIPELINE COMPLETE ====="
echo "Results: $EXPDIR"
