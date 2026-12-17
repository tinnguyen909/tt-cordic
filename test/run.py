# SPDX-License-Identifier: Apache-2.0
"""Run the tests without make (for Windows): python test/run.py"""
import pathlib
import sys

from cocotb_tools.check_results import get_results
from cocotb_tools.runner import get_runner

here = pathlib.Path(__file__).resolve().parent
build = here / "sim_build" / "runner"
runner = get_runner("icarus")
runner.build(
    sources=[here.parent / "src" / "project.v", here / "tb.v"],
    hdl_toplevel="tb",
    build_dir=build,
    build_args=["-Wall"],
    always=True,
)
results = runner.test(hdl_toplevel="tb", test_module="test", test_dir=here, build_dir=build)
total, failed = get_results(results)
print(f"{total - failed}/{total} passed")
sys.exit(bool(failed))
