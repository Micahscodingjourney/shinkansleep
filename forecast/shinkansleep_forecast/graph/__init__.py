"""Delay propagation across the Tokyo network: a small spatio-temporal GNN (docs/WAVE3.md section 2, docs/AI.md section 14).

Trained offline (GitHub Actions, PyTorch CPU) on the backend's history export; weights are exported as plain JSON
and run by the pure-TypeScript forward pass in backend/src/ml/graph/infer.ts. numpy-only modules (network, data,
synthetic) do not import torch.
"""
