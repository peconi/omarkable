/* omarkable-panel: the panel's power chip up before the frame comes (see panelpower.h).
 * SPDX-License-Identifier: MIT */
#include "panelpower.h"

#include <dirent.h>
#include <fcntl.h>
#include <stdio.h>
#include <string.h>
#include <sys/stat.h>
#include <unistd.h>

int omk_pp_init(struct omk_pp *pp, const char *drvdir) {
    memset(pp, 0, sizeof *pp);
    pp->enabled = 1;
    pp->rate_ms = 200;
    pp->rails_ms = 20000;
    DIR *d = opendir(drvdir);
    if (!d) return 0;
    struct dirent *de;
    while ((de = readdir(d))) {
        if (de->d_name[0] == '.') continue;
        char p[sizeof pp->path];
        struct stat st;
        if (snprintf(p, sizeof p, "%s/%s/enable_nowait", drvdir, de->d_name) >= (int)sizeof p) continue;
        if (stat(p, &st) == 0 && S_ISREG(st.st_mode)) {
            memcpy(pp->path, p, sizeof p);
            break;
        }
    }
    closedir(d);
    return pp->path[0] != 0;
}

void omk_pp_updated(struct omk_pp *pp, long long now) { pp->t_update = now; }

int omk_pp_kick(struct omk_pp *pp, long long now, int held) {
    if (!pp->path[0] || !pp->enabled || held) return 0;
    if (pp->t_update && now - pp->t_update < (long long)pp->rails_ms * 1000) {
        pp->skipped++;
        return 0;
    }
    if (pp->t_kick && now - pp->t_kick < (long long)pp->rate_ms * 1000) {
        pp->skipped++;
        return 0;
    }
    pp->t_kick = now; /* a failed write is not retried before rate_ms either */
    int fd = open(pp->path, O_WRONLY | O_CLOEXEC | O_NONBLOCK);
    if (fd < 0) {
        pp->errors++;
        return -1;
    }
    ssize_t w = write(fd, "1\n", 2);
    close(fd);
    if (w != 2) {
        pp->errors++;
        return -1;
    }
    pp->kicks++;
    return 1;
}
