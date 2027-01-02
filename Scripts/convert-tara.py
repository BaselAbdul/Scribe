#!/usr/bin/env python3
"""Tara in the format of whisper.cpp.

    python3 -m venv v && v/bin/pip install numpy mlx
    v/bin/python Scripts/convert-tara.py <folder with Tara> <a ggml large-v3 file> <out.bin>
    whisper-quantize out.bin ggml-tara-q8_0.bin q8_0
    swift Scripts/smaller-tara.swift ggml-tara-q8_0.bin ggml-tara-q5_0.bin     # for Macs with up to 16 GB

Tara (https://huggingface.co/Trelis/tara, Apache 2.0) is Whisper large-v3, trained further
on people who speak Hindi and English in one sentence. What was changed for Scribe:

- The word list and the sound filters come from the large-v3 file, which has the same ones.
- Tara marks such speech with a word of its own, <|mixedcode|>, which is past the end of the
  list that whisper.cpp knows. Its meaning is put in the place of <|startoflm|>, which
  Whisper never uses. Sources/ScribeTranscribe/MixedListener.swift says it there.
- The words after it in Tara's longer list are not used and are left out.

What it was made from: model.safetensors, SHA-256 48722cacd4a64028d785484b4d336ded216c401b52dc1f45a1686050835eac9b
"""
import json
import os
import struct
import sys

import mlx.core as mx
import numpy as np

tara, template, target = sys.argv[1:4]

with open(template, "rb") as f:
    magic, = struct.unpack("i", f.read(4))
    header = struct.unpack("11i", f.read(44))
    mels, bins = struct.unpack("2i", f.read(8))
    filters = f.read(4 * mels * bins)
    count, = struct.unpack("i", f.read(4))
    words = b""
    for _ in range(count):
        size = f.read(4)
        words += size + f.read(struct.unpack("i", size)[0])

config = json.load(open(os.path.join(tara, "config.json")))
added = json.load(open(os.path.join(tara, "added_tokens.json")))
mark, seat, known = added["<|mixedcode|>"], added["<|startoflm|>"], header[0]

RENAMED = [
    (".self_attn_layer_norm", ".attn_ln"), (".encoder_attn_layer_norm", ".cross_attn_ln"), (".self_attn", ".attn"), (".encoder_attn", ".cross_attn"),
    (".final_layer_norm", ".mlp_ln"), (".q_proj", ".query"), (".k_proj", ".key"), (".v_proj", ".value"), (".out_proj", ".out"), (".fc1", ".mlp.0"), (".fc2", ".mlp.2"),
    ("decoder.embed_tokens", "decoder.token_embedding"), ("decoder.embed_positions.weight", "decoder.positional_embedding"),
    ("encoder.embed_positions.weight", "encoder.positional_embedding"), ("encoder.layer_norm", "encoder.ln_post"), ("decoder.layer_norm", "decoder.ln"),
]
WHOLE = {"encoder.conv1.bias", "encoder.conv2.bias", "encoder.positional_embedding", "decoder.positional_embedding"}

with open(target, "wb") as out:
    out.write(struct.pack("i", magic))
    out.write(struct.pack("11i", known, config["max_source_positions"], config["d_model"], config["encoder_attention_heads"], config["encoder_layers"],
                          config["max_target_positions"], config["d_model"], config["decoder_attention_heads"], config["decoder_layers"], config["num_mel_bins"], 1))
    out.write(struct.pack("2i", mels, bins) + filters + struct.pack("i", count) + words)
    for key, value in mx.load(os.path.join(tara, "model.safetensors")).items():
        if key.startswith("proj_out"):
            continue
        name = key.replace("model.", "", 1).replace(".layers", ".blocks")
        for old, new in RENAMED:
            name = name.replace(old, new)
        array = np.array(value.astype(mx.float32))
        if name == "decoder.token_embedding.weight":
            array = array.copy()
            array[seat] = array[mark]
            array = array[:known]
        if name.endswith((".conv1.bias", ".conv2.bias")):
            array = array.reshape(-1, 1)
        half = array.ndim >= 2 and name not in WHOLE
        array = array.astype(np.float16 if half else np.float32)
        label = name.encode()
        out.write(struct.pack("iii", array.ndim, len(label), int(half)))
        out.write(struct.pack(f"{array.ndim}i", *reversed(array.shape)))
        out.write(label)
        array.tofile(out)
