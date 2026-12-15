@echo off
rem Start the bundled Swoopdrop brain on ws://127.0.0.1:8765 (loopback only).
rem Then, in another terminal: swoopdrop-windows --text "..." [--private APP]
"%~dp0brain\python\python.exe" -B -m swoopdrop.cli serve %*
