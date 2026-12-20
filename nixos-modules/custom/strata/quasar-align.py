#!/usr/bin/env python3
"""Prepare the llama-quantize inputs that align QUASAR's gate/up expert types.

QUASAR-QAT's GGUF sets `ffn_gate_exps.weight` to a different type than
`ffn_up_exps.weight` on some layers (the QAT allocation is per tensor).
Strata's expert-index pack and the engine's native expert format require one
type for the gate+up pair (`iq_pack.py`: "gate and up differ in type"), so the
fetch requantizes those layers' gate tensors to the up tensor's type with
llama-quantize. Every other tensor is byte-copied: llama-quantize's
`--tensor-type-file` names it at its current type, and a tensor whose target
type equals its current type is copied as it is.

    quasar-align.py --gguf SHARD1 --gguf2 SHARD2 --manifest MANIFEST \\
                    --types-out TYPES --imatrix-out IMATRIX

Reads the pinned shards' headers (not the weights) and writes:
  * --types-out   one `^name$=type` line per tensor of both shards, with the
                  manifest's `model.align.targets` applied;
  * --imatrix-out a legacy-format importance matrix with a uniform (all-ones)
                  entry for each tensor in `model.align.imatrix` — llama-quantize
                  bails out on an IQ3_XXS target without imatrix data, and
                  all-ones carries no importance weighting (weights-only
                  quantization).

The manifest and the shard headers must agree: a target tensor missing from the
shard fails here instead of surfacing as a llama-quantize error.
"""
import argparse
import json
import re
import struct

# ggml's type names (ggml.c type_traits `type_name`), the spelling
# llama-quantize's --tensor-type-file parses (it compares case-insensitively).
TYPE_NAMES = {
    0: "f32", 1: "f16", 2: "q4_0", 3: "q4_1", 6: "q5_0", 7: "q5_1", 8: "q8_0",
    9: "q8_1", 10: "q2_K", 11: "q3_K", 12: "q4_K", 13: "q5_K", 14: "q6_K",
    15: "q8_K", 16: "iq2_xxs", 17: "iq2_xs", 18: "iq3_xxs", 19: "iq1_s",
    20: "iq4_nl", 21: "iq3_s", 22: "iq2_s", 23: "iq4_xs", 29: "iq1_m",
    30: "bf16", 34: "tq1_0", 35: "tq2_0", 39: "mxfp4", 40: "nvfp4",
    41: "q1_0", 42: "q2_0",
}


def _str(d, o):
    (n,) = struct.unpack_from("<Q", d, o)
    return d[o + 8 : o + 8 + n], o + 8 + n


def _skip(d, o, t):
    if t in (0, 1, 7):
        return o + 1
    if t in (2, 3):
        return o + 2
    if t in (4, 5, 6):
        return o + 4
    if t == 8:
        return _str(d, o)[1]
    if t == 9:
        (at,) = struct.unpack_from("<I", d, o)
        (n,) = struct.unpack_from("<Q", d, o + 4)
        o += 12
        sizes = {0: 1, 1: 1, 2: 2, 3: 2, 4: 4, 5: 4, 6: 4, 7: 1, 10: 8, 11: 8, 12: 8}
        if at in sizes:
            return o + sizes[at] * n
        if at == 8:
            for _ in range(n):
                _, o = _str(d, o)
            return o
        if at == 9:
            for _ in range(n):
                o = _skip(d, o, 9)
            return o
        raise SystemExit("metadata array element type %d is not supported" % at)
    if t in (10, 11, 12):
        return o + 8
    raise SystemExit("metadata value type %d is not supported" % t)


def read_header(path):
    """[(name, dims, type_id)] of a GGUF v3 file's tensor table."""
    with open(path, "rb") as f:
        d = f.read(64 << 20)  # the header (metadata + tensor table), never the weights
    if d[:4] != b"GGUF":
        raise SystemExit("%s: not a GGUF file" % path)
    (version,) = struct.unpack_from("<I", d, 4)
    (n_tensors,) = struct.unpack_from("<Q", d, 8)
    (n_kv,) = struct.unpack_from("<Q", d, 16)
    if version != 3:
        raise SystemExit("%s: GGUF version %d, expected 3" % (path, version))
    o = 24
    for _ in range(n_kv):
        _, o = _str(d, o)
        (vt,) = struct.unpack_from("<I", d, o)
        o = _skip(d, o + 4, vt)
    out = []
    for _ in range(n_tensors):
        raw, o = _str(d, o)
        (nd,) = struct.unpack_from("<I", d, o)
        dims = struct.unpack_from("<%dQ" % nd, d, o + 4)
        (tt,) = struct.unpack_from("<I", d, o + 4 + 8 * nd)
        o += 4 + 8 * nd + 4 + 8  # dims, type, data offset
        out.append((raw.decode(), dims, tt))
    return out


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--gguf", required=True, help="shard 1 (also the file llama-quantize is given)")
    ap.add_argument("--gguf2", required=True, help="shard 2 (its tensors are named too, so they are copied)")
    ap.add_argument("--manifest", required=True, help="the model manifest JSON (model.align)")
    ap.add_argument("--types-out", required=True, help="the llama-quantize --tensor-type-file to write")
    ap.add_argument("--imatrix-out", required=True, help="the legacy-format imatrix file to write")
    a = ap.parse_args()

    with open(a.manifest) as f:
        m = json.load(f)
    align = m["model"]["align"]
    targets = align["targets"]
    imatrix = align["imatrix"]

    shard1 = read_header(a.gguf)
    shard2 = read_header(a.gguf2)
    by_name = {n: (dims, tt) for n, dims, tt in shard1}
    for what, names in (("targets", targets), ("imatrix", imatrix)):
        missing = [n for n in names if n not in by_name]
        if missing:
            raise SystemExit("align.%s names tensors the shard does not have: %s" % (what, ", ".join(missing)))

    lines = []
    for n, dims, tt in shard1 + shard2:
        want = targets.get(n)
        if want is None:
            if tt not in TYPE_NAMES:
                raise SystemExit("%s: unknown ggml type %d" % (n, tt))
            want = TYPE_NAMES[tt]
        lines.append("^%s$=%s" % (re.escape(n), want))
    with open(a.types_out, "w") as f:
        f.write("\n".join(lines) + "\n")

    # llama-quantize's size check for an imatrix entry is ne[0] * ne[2] * ne[3].
    with open(a.imatrix_out, "wb") as f:
        f.write(struct.pack("<i", len(imatrix)))
        for n in imatrix:
            dims, _ = by_name[n]
            ne0 = dims[0]
            ne2 = dims[2] if len(dims) > 2 else 1
            ne3 = dims[3] if len(dims) > 3 else 1
            nval = ne0 * ne2 * ne3
            name = n.encode()
            f.write(struct.pack("<i", len(name)))
            f.write(name)
            f.write(struct.pack("<i", 1))  # ncall: load_imatrix divides the sums by it
            f.write(struct.pack("<i", nval))
            f.write(struct.pack("<%df" % nval, *([1.0] * nval)))
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
