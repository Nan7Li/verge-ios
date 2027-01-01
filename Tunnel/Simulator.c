// The simulator has no VPN, and the core is only built for the device.
#include <TargetConditionals.h>
#if TARGET_OS_SIMULATOR
#include <string.h>
char *VergeStart(char *home, int port, char *secret, int fresh) { return strdup("no VPN in the simulator"); }
void VergeStop(void) {}
void VergeNetworkChanged(void) {}
void VergeNetworkIs(int kind) {}
void VergeTrim(void) {}
#endif
