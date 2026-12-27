#include "my_application.h"

#include <limits.h>
#include <string.h>
#include <strings.h>
#include <unistd.h>

#include <string>

// `xprs x1watt@xprs.chat` in a terminal is the terminal program, not the
// window: a launch with any word that is not a link (xprs://,
// https://xprs.dev/, what the desktop entry passes) is handed to
// lib/xprs-cli beside this program (bin/xprs_cli.dart, docs/plan-ssh.md F).
// The rule is XprsCommandLine.wantsTerminal in the core, said again here
// because it is decided before any Dart runs.
static bool is_link(const char* a) {
  return strncasecmp(a, "xprs://", 7) == 0 ||
         strncasecmp(a, "https://xprs.dev/", 17) == 0;
}

static void hand_to_terminal_program(int argc, char** argv) {
  bool wanted = false;
  for (int i = 1; i < argc; i++) {
    if (argv[i][0] != '\0' && !is_link(argv[i])) wanted = true;
  }
  if (!wanted) return;
  char self[PATH_MAX];
  ssize_t n = readlink("/proc/self/exe", self, sizeof(self) - 1);
  if (n <= 0) return;
  self[n] = '\0';
  std::string cli(self);
  size_t slash = cli.rfind('/');
  if (slash == std::string::npos) return;
  cli = cli.substr(0, slash) + "/lib/xprs-cli";
  if (access(cli.c_str(), X_OK) != 0) return;
  argv[0] = const_cast<char*>(cli.c_str());
  execv(cli.c_str(), argv);
  // Not started: the window opens, as before there was a terminal program.
}

int main(int argc, char** argv) {
  hand_to_terminal_program(argc, argv);
  g_autoptr(MyApplication) app = my_application_new();
  return g_application_run(G_APPLICATION(app), argc, argv);
}
