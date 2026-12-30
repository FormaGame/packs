# Hello

The first log marks script evaluation. Register binds hello to this resource. The callback returns a success code, display message and resource ID. Failed registration logs the reason and raises an error before installing lifecycle hooks. OnStart and OnStop log transitions. In a compatible client /hello should print “Hello from Forma!”.
