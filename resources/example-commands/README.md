# Command walkthrough

Register one root with five named handlers. The native bridge should bind arguments by name, reject missing required values and remove owned commands when the resource stops.

| Input | Expected message |
| --- | --- |
| /example greet Daniel | Hi, Daniel |
| /example greet Daniel formal | Welcome, Daniel |
| /example add 5 10 | 15 |
| /example echo "Hello Forma" | Hello Forma |
| /example status | Hello from Forma! via the hello dependency |
| /example resource | forma.example-commands |

These expectations require the SDK 0.1.0 binding. Failed nested commands return their original failure.
