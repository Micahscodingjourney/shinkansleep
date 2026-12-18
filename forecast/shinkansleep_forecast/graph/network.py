"""The static network graph (backend/src/ml/graph/network.json) and its normalized adjacency.

Same matrix as backend/src/ml/graph/network.ts: A_hat = D^-1/2 (A + I) D^-1/2 with A's entries the edge-kind
weights (Kipf & Welling 2017).
"""

from __future__ import annotations

import json
import os
from dataclasses import dataclass, field

import numpy as np

DEFAULT_PATH = os.path.normpath(os.path.join(os.path.dirname(__file__), "..", "..", "..", "backend", "src", "ml", "graph", "network.json"))


@dataclass
class Network:
    raw: dict
    lines: list[str]
    nodes: list[str]
    node_line: np.ndarray  # [N] line index
    node_index: dict[str, int]
    line_index: dict[str, int]
    line_nodes: list[list[int]] = field(default_factory=list)

    @property
    def hash(self) -> str:
        return self.raw["hash"]

    @property
    def num_nodes(self) -> int:
        return len(self.nodes)

    def adjacency(self) -> np.ndarray:
        """Dense normalized adjacency with self loops, float64 [N, N]."""
        n = self.num_nodes
        weights = self.raw["edgeWeights"]
        deg = np.ones(n)
        for a, _b, k in self.raw["edges"]:
            deg[a] += weights[k]
        a_hat = np.zeros((n, n))
        a_hat[np.arange(n), np.arange(n)] = 1.0 / deg
        for a, b, k in self.raw["edges"]:
            a_hat[a, b] += weights[k] / np.sqrt(deg[a] * deg[b])
        return a_hat


def load_network(path: str = DEFAULT_PATH) -> Network:
    with open(path, encoding="utf-8") as f:
        raw = json.load(f)
    lines = list(raw["lines"])
    line_index = {l: i for i, l in enumerate(lines)}
    nodes = list(raw["nodes"])
    node_line = np.array([line_index[n.split(":", 1)[0]] for n in nodes], dtype=np.int64)
    line_nodes: list[list[int]] = [[] for _ in lines]
    for i, li in enumerate(node_line):
        line_nodes[int(li)].append(i)
    return Network(raw=raw, lines=lines, nodes=nodes, node_line=node_line, node_index={n: i for i, n in enumerate(nodes)}, line_index=line_index, line_nodes=line_nodes)
