# KNX group telegram monitor

A small, receive-only application that prints group telegrams received
through the KNX/IP tunnel on the EIBPORT. It runs only
while the computer is on and the program is running; it is not an unattended
recorder. It does not send group reads or writes, though the tunnel uses
connection and keepalive messages.

The monitor loads device names, group names and DPTs from
`integration\knx\Bohnapfelweg.json` at startup. Update the ETS project export
when the installation changes, then restart the monitor. The JSON file must
exist and be readable; startup fails if it cannot be loaded.

The EIBPORT address is configured in `monitor_bus.py`. Its tunneling must
be enabled and a tunnel slot must be free. The default KNX/IP port is UDP
3671. Use a trusted local network; do not expose KNX/IP to the internet.

## Run on Windows

From the repository root in PowerShell, with Python 3.11 or newer:

```powershell
python -m venv integration\xknx\.venv
integration\xknx\.venv\Scripts\python -m pip install -r integration\xknx\requirements.txt
integration\xknx\.venv\Scripts\python integration\xknx\monitor_bus.py
```

Events, including connection changes and group telegrams, are printed and
written to a new `integration\xknx\bus-monitor-YYYY-MM-DD_HH-MM-SS-...log`
on each start. The filename uses local start time and a unique suffix, and the
full path is printed at startup. Existing logs, including the previous
`scene-monitor.log`, are not changed. The log remains the same if a run spans
midnight. Logs are ignored by Git but contain private home activity data;
restrict access and delete them when no longer needed. There is no automatic
rotation or retention limit, so monitor their size.

Trigger a scene and look for a `GroupValueWrite` on `0/0/1`. Scene lines include
the source, group address, raw byte, one-based scene number and recall/learn action.
For example, `raw=6 scene=7 action=recall` corresponds to bus value 6 and
scene number 7. Entries also show project names and, for writes and responses,
decoded values when the project specifies a complete DPT supported by xknx.
Raw values remain in the output. Unknown addresses are labeled `unknown`;
missing, incomplete or unsupported DPTs are not guessed. A group read contains
no value. Stop with Ctrl+C.
Connection changes are printed; telegrams cannot be observed while disconnected.
This only observes group telegrams delivered through the tunnel; it is not a
physical bus monitor and does not capture individual-address telegrams or
EIBPORT-only virtual group addresses.

To run the focused tests:

```powershell
integration\xknx\.venv\Scripts\python -m unittest discover -s integration\xknx -p "test_*.py"
```
