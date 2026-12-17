#!/usr/bin/env python3
"""Trainer smoke: import jax/mujoco, step a stock MJX model in a batch, print steps/s.

  train_probe.py --cpu    CI-safe: forces the CPU backend (no GPU needed)
  train_probe.py          on a pod: requires a JAX GPU device and fails otherwise
"""
import argparse
import os
import sys
import time

ap = argparse.ArgumentParser()
ap.add_argument("--cpu", action="store_true")
ap.add_argument("--batch", type=int, default=0, help="default 4096 on GPU, 8 on CPU")
ap.add_argument("--steps", type=int, default=100)
args = ap.parse_args()
if args.cpu:
    os.environ["JAX_PLATFORMS"] = "cpu"

import jax
import mujoco
from mujoco import mjx

XML = """
<mujoco><option timestep="0.002"/>
  <worldbody><geom type="plane" size="5 5 .1"/>
    <body pos="0 0 1"><freejoint/><geom type="box" size=".1 .1 .1" mass="1"/></body>
    <body pos="0 0 2"><joint type="hinge" axis="0 1 0"/><geom type="capsule" size=".05" fromto="0 0 0 0 0 -.5"/></body>
  </worldbody></mujoco>"""

devices = jax.devices()
print("jax", jax.__version__, "mujoco", mujoco.__version__, "devices", devices)
gpu = any(d.platform == "gpu" for d in devices)
if not args.cpu and not gpu:
    sys.exit("FAIL: no JAX GPU device (is the NVIDIA driver injected?)")
batch = args.batch or (4096 if gpu else 8)
m = mujoco.MjModel.from_xml_string(XML)
mx = mjx.put_model(m)
d0 = mjx.make_data(mx)
data = jax.vmap(lambda _: d0)(jax.numpy.arange(batch))


@jax.jit
def run(data):
    def body(d, _):
        return jax.vmap(lambda x: mjx.step(mx, x))(d), None
    return jax.lax.scan(body, data, None, length=args.steps)[0]


jax.block_until_ready(run(data))  # compile
t = time.perf_counter()
out = jax.block_until_ready(run(data))
dt = time.perf_counter() - t
z = float(out.qpos[:, 2].mean())
assert z == z and z < 1.0, f"unexpected state z={z}"
print(f"OK backend={'gpu' if gpu and not args.cpu else 'cpu'} batch={batch} "
      f"steps/s={batch * args.steps / dt:,.0f}")
