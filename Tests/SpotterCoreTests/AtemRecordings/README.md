What four real ATEM switchers said when a program connected, from the MIT-licensed
[atem-connection](https://github.com/Sofie-Automation/sofie-atem-connection) library (see LICENSE).
One packet a line, in hex. Trimmed to the messages Spotter reads; streaming settings and everything
else were taken out. The last line of the Mini Extreme ISO G2 is its stream's state, the service's name
(cut off before the address and key) and its recorder's state. `AtemTests` reads these to prove Spotter understands real switchers.
