"""The spatio-temporal GNN ("stgnn-v1") in PyTorch, and its plain-JSON weight export.

In the spirit of STGCN (Yu, Yin & Zhu 2018, IJCAI, arXiv:1709.04875) and DCRNN (Li, Yu, Shahabi & Liu 2018, ICLR,
arXiv:1707.01926), kept to about 2k parameters so the server can run it in plain TypeScript:

    per step s:  H1 = relu(A_hat X_s W1^T + b1);  H2 = relu(A_hat H1 W2^T + b2)     GCN layers (Kipf & Welling 2017)
                 h  = GRUCell([X_s ; H2], h)                                        shared over nodes (Cho et al. 2014)
    per line L:  z_L = [mean_{v in L} h_v ; max_{v in L} h_v ; X_last(L)[0, 1, 2, 5]]
                 p_L,k = sigmoid(head_k . z_L + head_b_k + (1 - delayedNow_L) lineBias_L,k)   k = 15 / 30 / 60 min

The per-line offset only applies while the line is not delayed now (feature 5), so the model nests the gate's
baseline: with the hidden part of the head at zero it is a global persistence rate for delayed lines and a per-line
base rate otherwise. `init_at_baseline` starts training exactly there.

backend/src/ml/graph/infer.ts is the same computation; test/graph/parity.test.ts checks it on a fixture written here.
"""

from __future__ import annotations

import numpy as np
import torch
from torch import nn

from .data import HEAD_LINE_FEATURES, HORIZONS_MIN, NUM_FEATURES, WINDOW_STEPS
from .network import Network

ARCH = "stgnn-v1"


class STGNN(nn.Module):
    def __init__(self, net: Network, hidden1: int = 8, hidden2: int = 8, gru_hidden: int = 16):
        super().__init__()
        self.net = net
        self.hidden1, self.hidden2, self.gru_hidden = hidden1, hidden2, gru_hidden
        self.register_buffer("a_hat", torch.tensor(net.adjacency(), dtype=torch.float32))
        self.gc1 = nn.Linear(NUM_FEATURES, hidden1)
        self.gc2 = nn.Linear(hidden1, hidden2)
        self.gru = nn.GRUCell(NUM_FEATURES + hidden2, gru_hidden)
        self.head = nn.Linear(2 * gru_hidden + len(HEAD_LINE_FEATURES), len(HORIZONS_MIN))
        self.line_bias = nn.Parameter(torch.zeros(len(net.lines), len(HORIZONS_MIN)))
        # Per-line first node (for the line's own current features) and a padded node table for max pooling.
        self.register_buffer("line_first", torch.tensor([nodes[0] for nodes in net.line_nodes], dtype=torch.long))
        width = max(len(n) for n in net.line_nodes)
        idx = torch.zeros(len(net.lines), width, dtype=torch.long)
        mask = torch.zeros(len(net.lines), width, dtype=torch.bool)
        for li, nodes in enumerate(net.line_nodes):
            idx[li, : len(nodes)] = torch.tensor(nodes)
            mask[li, : len(nodes)] = True
        self.register_buffer("pool_idx", idx)
        self.register_buffer("pool_mask", mask)

    def _gcn(self, x: torch.Tensor, layer: nn.Linear) -> torch.Tensor:
        # x [B, N, D] -> relu(A_hat (x W^T) + b): bias after propagation, as in infer.ts.
        return torch.relu(torch.matmul(self.a_hat, torch.matmul(x, layer.weight.T)) + layer.bias)

    def logits(self, x: torch.Tensor) -> torch.Tensor:
        """x [B, W, N, F] -> logits [B, L, H]."""
        B, W, N, F = x.shape
        h = x.new_zeros(B * N, self.gru_hidden)
        for s in range(W):
            xs = x[:, s]
            h2 = self._gcn(self._gcn(xs, self.gc1), self.gc2)
            inp = torch.cat([xs, h2], dim=-1).reshape(B * N, -1)
            h = self.gru(inp, h)
        h = h.reshape(B, N, self.gru_hidden)
        g = h[:, self.pool_idx]  # [B, L, width, G]
        m = self.pool_mask[None, :, :, None]
        count = self.pool_mask.sum(dim=1).clamp(min=1)[None, :, None]
        mean = (g * m).sum(dim=2) / count
        mx = g.masked_fill(~m, float("-inf")).max(dim=2).values
        last = x[:, -1][:, self.line_first][:, :, list(HEAD_LINE_FEATURES)]
        z = torch.cat([mean, mx, last], dim=-1)
        delayed_now = last[:, :, -1:]  # feature 5 (last of HEAD_LINE_FEATURES)
        return self.head(z) + (1 - delayed_now) * self.line_bias[None]

    def init_at_baseline(self, q: np.ndarray, pi: np.ndarray, hidden_scale: float = 0.1) -> None:
        """Start at the gate's baseline: lineBias = logit(q_L,h), delayed-now weight = logit(pi_h), head bias 0,
        the hidden part of the head small (so the GNN still gets gradients)."""
        q = np.clip(q, 1e-4, 1 - 1e-4)
        pi = np.clip(pi, 1e-4, 1 - 1e-4)
        with torch.no_grad():
            self.line_bias.copy_(torch.tensor(np.log(q / (1 - q)), dtype=torch.float32))
            self.head.weight.mul_(hidden_scale)
            self.head.weight[:, -len(HEAD_LINE_FEATURES) :] = 0.0
            self.head.weight[:, -1] = torch.tensor(np.log(pi / (1 - pi)), dtype=torch.float32)
            self.head.bias.zero_()

    def forward(self, x: torch.Tensor) -> torch.Tensor:
        return torch.sigmoid(self.logits(x))


def _r(v: float) -> float:
    """7 significant digits: small JSON, and the TS parity check uses the rounded values too."""
    return float(f"{v:.7g}")


def _mat(t: torch.Tensor) -> list:
    a = t.detach().cpu().double().numpy()
    if a.ndim == 1:
        return [_r(v) for v in a]
    return [[_r(v) for v in row] for row in a]


def export_weights(model: STGNN) -> dict:
    """Plain-JSON weights (GnnWeights in backend/src/ml/graph/types.ts). Matrices are row-major [out][in]."""
    return {
        "schemaVersion": 1,
        "networkHash": model.net.hash,
        "arch": ARCH,
        "numFeatures": NUM_FEATURES,
        "hidden1": model.hidden1,
        "hidden2": model.hidden2,
        "gruHidden": model.gru_hidden,
        "windowSteps": WINDOW_STEPS,
        "horizonsMin": list(HORIZONS_MIN),
        "gc1": {"w": _mat(model.gc1.weight), "b": _mat(model.gc1.bias)},
        "gc2": {"w": _mat(model.gc2.weight), "b": _mat(model.gc2.bias)},
        "gru": {"wIh": _mat(model.gru.weight_ih), "wHh": _mat(model.gru.weight_hh), "bIh": _mat(model.gru.bias_ih), "bHh": _mat(model.gru.bias_hh)},
        "head": {"w": _mat(model.head.weight), "b": _mat(model.head.bias)},
        "lineBias": _mat(model.line_bias),
    }


def load_weights(net: Network, w: dict) -> STGNN:
    """Inverse of export_weights (used to compute parity outputs with exactly the exported, rounded values)."""
    m = STGNN(net, w["hidden1"], w["hidden2"], w["gruHidden"])
    t = lambda v: torch.tensor(np.asarray(v, dtype=np.float64), dtype=torch.float32)  # noqa: E731
    with torch.no_grad():
        m.gc1.weight.copy_(t(w["gc1"]["w"]))
        m.gc1.bias.copy_(t(w["gc1"]["b"]))
        m.gc2.weight.copy_(t(w["gc2"]["w"]))
        m.gc2.bias.copy_(t(w["gc2"]["b"]))
        m.gru.weight_ih.copy_(t(w["gru"]["wIh"]))
        m.gru.weight_hh.copy_(t(w["gru"]["wHh"]))
        m.gru.bias_ih.copy_(t(w["gru"]["bIh"]))
        m.gru.bias_hh.copy_(t(w["gru"]["bHh"]))
        m.head.weight.copy_(t(w["head"]["w"]))
        m.head.bias.copy_(t(w["head"]["b"]))
        m.line_bias.copy_(t(w["lineBias"]))
    return m


def count_parameters(model: STGNN) -> int:
    return sum(p.numel() for p in model.parameters())
