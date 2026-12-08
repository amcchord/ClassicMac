#include <CoreFoundation/CoreFoundation.h>
#include <Security/Security.h>
#include <arpa/inet.h>
#include <dispatch/dispatch.h>
#include <errno.h>
#include <fcntl.h>
#include <launch.h>
#include <netinet/in.h>
#include <signal.h>
#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/socket.h>
#include <sys/stat.h>
#include <sys/types.h>
#include <sys/uio.h>
#include <sys/un.h>
#include <unistd.h>
#include <vmnet/vmnet.h>
#include <xpc/xpc.h>

/* -------------------------------------------------------------------------- */
/* Minimal JSON field extraction                                              */
/* -------------------------------------------------------------------------- */

static bool json_get_string(const char *json, const char *key, char *out, size_t out_sz) {
    if (!json || !key || !out || out_sz == 0) {
        return false;
    }
    char pattern[128];
    snprintf(pattern, sizeof(pattern), "\"%s\"", key);
    const char *p = strstr(json, pattern);
    if (!p) {
        return false;
    }
    p += strlen(pattern);
    while (*p == ' ' || *p == '\t' || *p == ':') {
        p++;
    }
    if (*p != '"') {
        return false;
    }
    p++;
    size_t idx = 0;
    while (*p && *p != '"') {
        if (*p == '\\' && p[1] != '\0') {
            p++;
        }
        if (idx + 1 >= out_sz) {
            return false;
        }
        out[idx++] = *p++;
    }
    if (*p != '"') {
        return false;
    }
    out[idx] = '\0';
    return true;
}

static bool json_write_line(int fd, const char *line) {
    size_t len = strlen(line);
    size_t sent = 0;
    while (sent < len) {
        ssize_t n = write(fd, line + sent, len - sent);
        if (n < 0) {
            if (errno == EINTR) {
                continue;
            }
            return false;
        }
        sent += (size_t)n;
    }
    return true;
}

static void json_send_error(int fd, const char *code, const char *message) {
    char buf[1024];
    snprintf(buf, sizeof(buf),
             "{\"ok\":false,\"error\":\"%s\",\"message\":\"%s\"}\n",
             code ? code : "error",
             message ? message : "unknown error");
    (void)json_write_line(fd, buf);
}

/* -------------------------------------------------------------------------- */
/* Path & peer credential verification                                        */
/* -------------------------------------------------------------------------- */

static bool has_prefix(const char *s, const char *prefix) {
    return strncmp(s, prefix, strlen(prefix)) == 0;
}

static bool validate_ipc_socket_path(const char *path, uid_t peer_uid) {
    if (!path || path[0] != '/') {
        return false;
    }
    size_t len = strlen(path);
    struct sockaddr_un dummy;
    if (len == 0 || len >= sizeof(dummy.sun_path)) {
        return false;
    }
    if (strstr(path, "/../") != NULL || has_prefix(path, "../") ||
        (len >= 3 && strcmp(path + len - 3, "/..") == 0)) {
        return false;
    }

    bool allowed_root =
        has_prefix(path, "/tmp/ClassicMac-") ||
        has_prefix(path, "/private/tmp/ClassicMac-") ||
        has_prefix(path, "/var/folders/") ||
        has_prefix(path, "/private/var/folders/");
    if (!allowed_root) {
        return false;
    }

    /* Check parent directory resolves cleanly inside allowed user-owned IPC roots. */
    char parent[512];
    snprintf(parent, sizeof(parent), "%s", path);
    char *slash = strrchr(parent, '/');
    if (!slash || slash == parent) {
        return false;
    }
    *slash = '\0';

    char resolved[PATH_MAX];
    if (!realpath(parent, resolved)) {
        return false;
    }
    bool resolved_root =
        has_prefix(resolved, "/private/tmp/ClassicMac-") ||
        has_prefix(resolved, "/private/var/folders/");
    if (!resolved_root) {
        return false;
    }

    struct stat st;
    if (lstat(resolved, &st) != 0 || !S_ISDIR(st.st_mode)) {
        return false;
    }
    if (st.st_uid != peer_uid && st.st_uid != geteuid()) {
        return false;
    }
    return true;
}

static CFStringRef copy_self_team_id(void) {
    SecCodeRef self_code = NULL;
    if (SecCodeCopySelf(kSecCSDefaultFlags, &self_code) != errSecSuccess || !self_code) {
        return NULL;
    }
    CFDictionaryRef info = NULL;
    CFStringRef team = NULL;
    if (SecCodeCopySigningInformation(self_code, kSecCSSigningInformation, &info) == errSecSuccess && info) {
        CFTypeRef val = CFDictionaryGetValue(info, kSecCodeInfoTeamIdentifier);
        if (val && CFGetTypeID(val) == CFStringGetTypeID()) {
            team = (CFStringRef)CFRetain(val);
        }
        CFRelease(info);
    }
    CFRelease(self_code);
    return team;
}

static bool verify_peer_client(int client_fd, uid_t *out_uid, gid_t *out_gid) {
    uid_t euid = (uid_t)-1;
    gid_t egid = (gid_t)-1;
    if (getpeereid(client_fd, &euid, &egid) != 0) {
        return false;
    }

    if (geteuid() != 0) {
        if (euid != geteuid()) {
            fprintf(stderr, "[nethelper] rejected peer uid %u (expected %u)\n",
                    (unsigned)euid, (unsigned)geteuid());
            return false;
        }
        *out_uid = euid;
        *out_gid = egid;
        return true;
    }

    pid_t peer_pid = 0;
    socklen_t pid_len = sizeof(peer_pid);
    if (getsockopt(client_fd, SOL_LOCAL, LOCAL_PEERPID, &peer_pid, &pid_len) != 0 || peer_pid <= 0) {
        fprintf(stderr, "[nethelper] failed to query LOCAL_PEERPID\n");
        return false;
    }

    CFNumberRef pid_num = CFNumberCreate(kCFAllocatorDefault, kCFNumberIntType, &peer_pid);
    const void *keys[] = { kSecGuestAttributePid };
    const void *vals[] = { pid_num };
    CFDictionaryRef attrs = CFDictionaryCreate(
        kCFAllocatorDefault, keys, vals, 1,
        &kCFTypeDictionaryKeyCallBacks, &kCFTypeDictionaryValueCallBacks);
    CFRelease(pid_num);

    SecCodeRef peer_code = NULL;
    OSStatus rc = SecCodeCopyGuestWithAttributes(NULL, attrs, kSecCSDefaultFlags, &peer_code);
    CFRelease(attrs);
    if (rc != errSecSuccess || !peer_code) {
        fprintf(stderr, "[nethelper] SecCodeCopyGuestWithAttributes failed (%d)\n", (int)rc);
        return false;
    }

    CFStringRef self_team = copy_self_team_id();
    bool authorized = false;
    if (self_team && CFStringGetLength(self_team) > 0) {
        CFDictionaryRef peer_info = NULL;
        if (SecCodeCopySigningInformation(peer_code, kSecCSSigningInformation, &peer_info) == errSecSuccess && peer_info) {
            CFTypeRef peer_team = CFDictionaryGetValue(peer_info, kSecCodeInfoTeamIdentifier);
            if (peer_team && CFGetTypeID(peer_team) == CFStringGetTypeID() &&
                CFStringCompare(self_team, (CFStringRef)peer_team, 0) == kCFCompareEqualTo) {
                authorized = (SecCodeCheckValidity(peer_code, kSecCSDefaultFlags, NULL) == errSecSuccess);
            }
            CFRelease(peer_info);
        }
    } else {
        /* Unsigned / ad-hoc helper installed manually: restrict to bundle identifier */
        CFDictionaryRef peer_info = NULL;
        if (SecCodeCopySigningInformation(peer_code, kSecCSSigningInformation, &peer_info) == errSecSuccess && peer_info) {
            CFTypeRef ident = CFDictionaryGetValue(peer_info, kSecCodeInfoIdentifier);
            if (ident && CFGetTypeID(ident) == CFStringGetTypeID()) {
                authorized = CFStringHasPrefix((CFStringRef)ident, CFSTR("com.classicmac."));
            }
            CFRelease(peer_info);
        }
    }

    if (self_team) {
        CFRelease(self_team);
    }
    CFRelease(peer_code);

    if (!authorized) {
        fprintf(stderr, "[nethelper] peer PID %d failed code signature verification\n", (int)peer_pid);
        return false;
    }

    *out_uid = euid;
    *out_gid = egid;
    return true;
}

/* -------------------------------------------------------------------------- */
/* CIDR parsing for vmnet shared / host subnets                               */
/* -------------------------------------------------------------------------- */

static bool parse_cidr_v4(const char *cidr,
                          char *start_ip, size_t start_sz,
                          char *end_ip, size_t end_sz,
                          char *mask_ip, size_t mask_sz) {
    if (!cidr || cidr[0] == '\0') {
        return false;
    }
    char copy[64];
    snprintf(copy, sizeof(copy), "%s", cidr);
    char *slash = strchr(copy, '/');
    if (!slash) {
        return false;
    }
    *slash = '\0';
    int prefix = atoi(slash + 1);
    if (prefix < 8 || prefix > 30) {
        return false;
    }

    struct in_addr addr;
    if (inet_pton(AF_INET, copy, &addr) != 1) {
        return false;
    }

    uint32_t ip_host = ntohl(addr.s_addr);
    uint32_t mask_host = prefix == 0 ? 0u : (~0u << (32 - prefix));
    uint32_t net_host = ip_host & mask_host;
    uint32_t bcast_host = net_host | (~mask_host);
    if (bcast_host - net_host < 4) {
        return false;
    }

    struct in_addr start_a = { .s_addr = htonl(net_host + 1) };
    struct in_addr end_a   = { .s_addr = htonl(bcast_host - 1) };
    struct in_addr mask_a  = { .s_addr = htonl(mask_host) };

    inet_ntop(AF_INET, &start_a, start_ip, (socklen_t)start_sz);
    inet_ntop(AF_INET, &end_a, end_ip, (socklen_t)end_sz);
    inet_ntop(AF_INET, &mask_a, mask_ip, (socklen_t)mask_sz);
    return true;
}

/* -------------------------------------------------------------------------- */
/* Active session state (one client connection -> one dgram/vmnet bridge)     */
/* -------------------------------------------------------------------------- */

typedef struct {
    int client_fd;
    int dgram_fd;
    char helper_sock_path[256];
    struct sockaddr_un qemu_addr;
    socklen_t qemu_addr_len;
    interface_ref iface;
    size_t max_pkt_size;
    bool mock_loopback;
    bool closed;
    dispatch_queue_t queue;
    dispatch_source_t dgram_read_src;
    dispatch_source_t ctrl_read_src;
    uint64_t packets_rx;
    uint64_t packets_tx;
} HelperSession;

static void close_session(HelperSession *s) {
    if (!s || s->closed) {
        return;
    }
    s->closed = true;

    if (s->dgram_read_src) {
        dispatch_source_cancel(s->dgram_read_src);
        dispatch_release(s->dgram_read_src);
        s->dgram_read_src = NULL;
    }
    if (s->ctrl_read_src) {
        dispatch_source_cancel(s->ctrl_read_src);
        dispatch_release(s->ctrl_read_src);
        s->ctrl_read_src = NULL;
    }

    if (s->iface) {
        interface_ref iface = s->iface;
        s->iface = NULL;
        (void)vmnet_interface_set_event_callback(iface, 0, NULL, NULL);
        dispatch_semaphore_t done = dispatch_semaphore_create(0);
        vmnet_stop_interface(iface, dispatch_get_global_queue(QOS_CLASS_DEFAULT, 0),
            ^(vmnet_return_t status) {
                (void)status;
                dispatch_semaphore_signal(done);
            });
        dispatch_semaphore_wait(done, dispatch_time(DISPATCH_TIME_NOW, 2 * NSEC_PER_SEC));
        dispatch_release(done);
    }

    if (s->dgram_fd >= 0) {
        close(s->dgram_fd);
        s->dgram_fd = -1;
    }
    if (s->helper_sock_path[0] != '\0') {
        unlink(s->helper_sock_path);
        s->helper_sock_path[0] = '\0';
    }
    if (s->client_fd >= 0) {
        close(s->client_fd);
        s->client_fd = -1;
    }
    if (s->queue) {
        dispatch_release(s->queue);
        s->queue = NULL;
    }
    free(s);
}

static void handle_dgram_readable(HelperSession *s) {
    uint8_t buf[65536];
    for (;;) {
        ssize_t n = recvfrom(s->dgram_fd, buf, sizeof(buf), 0, NULL, NULL);
        if (n < 0) {
            if (errno == EAGAIN || errno == EWOULDBLOCK) {
                break;
            }
            if (errno == EINTR) {
                continue;
            }
            break;
        }
        if (n < 14) {
            continue;
        }

        s->packets_rx++;

        if (s->mock_loopback) {
            uint16_t ethertype = ((uint16_t)buf[12] << 8) | (uint16_t)buf[13];
            fprintf(stderr,
                    "[nethelper:mock-loopback] rx %zd bytes "
                    "dst=%02x:%02x:%02x:%02x:%02x:%02x "
                    "src=%02x:%02x:%02x:%02x:%02x:%02x ethertype=0x%04x\n",
                    n,
                    buf[0], buf[1], buf[2], buf[3], buf[4], buf[5],
                    buf[6], buf[7], buf[8], buf[9], buf[10], buf[11],
                    ethertype);
            fflush(stderr);

            /* Reflect only IEEE 802.1 Local Experimental EtherType (0x88b5) frames
               back to QEMU so unit tests verify round-trip dgram forwarding without
               injecting spurious reflected ARP frames into real OS 9/OS X guests. */
            if (ethertype == 0x88b5) {
                uint8_t reply[65536];
                memcpy(reply, buf, (size_t)n);
                memcpy(reply, buf + 6, 6);
                memcpy(reply + 6, buf, 6);
                reply[6] ^= 0x02;
                ssize_t sent = sendto(s->dgram_fd, reply, (size_t)n, 0,
                                      (struct sockaddr *)&s->qemu_addr, s->qemu_addr_len);
                if (sent > 0) {
                    s->packets_tx++;
                }
            }
            continue;
        }

        if (s->iface) {
            struct iovec iov = {
                .iov_base = buf,
                .iov_len = (size_t)n,
            };
            struct vmpktdesc pkt = {
                .vm_pkt_size = (size_t)n,
                .vm_pkt_iov = &iov,
                .vm_pkt_iovcnt = 1,
                .vm_flags = 0,
            };
            int cnt = 1;
            vmnet_return_t vrc = vmnet_write(s->iface, &pkt, &cnt);
            if (vrc == VMNET_SUCCESS && cnt > 0) {
                s->packets_tx++;
            }
        }
    }
}

static void handle_vmnet_packets(HelperSession *s) {
    if (!s || !s->iface || s->closed) {
        return;
    }
    size_t cap = s->max_pkt_size > 1514 ? s->max_pkt_size + 64 : 2048;
    if (cap > 65536) {
        cap = 65536;
    }
    uint8_t buf[65536];
    for (int i = 0; i < 64; i++) {
        struct iovec iov = {
            .iov_base = buf,
            .iov_len = cap,
        };
        struct vmpktdesc pkt = {
            .vm_pkt_size = cap,
            .vm_pkt_iov = &iov,
            .vm_pkt_iovcnt = 1,
            .vm_flags = 0,
        };
        int cnt = 1;
        vmnet_return_t rc = vmnet_read(s->iface, &pkt, &cnt);
        if (rc != VMNET_SUCCESS || cnt <= 0) {
            break;
        }
        (void)sendto(s->dgram_fd, buf, pkt.vm_pkt_size, 0,
                     (struct sockaddr *)&s->qemu_addr, s->qemu_addr_len);
    }
}

static void serve_client(int client_fd, bool mock_loopback) {
    uid_t peer_uid = 0;
    gid_t peer_gid = 0;
    if (!verify_peer_client(client_fd, &peer_uid, &peer_gid)) {
        json_send_error(client_fd, "unauthorized", "Client failed peer credential or code signature check.");
        close(client_fd);
        return;
    }

    char line[4096];
    size_t pos = 0;
    while (pos + 1 < sizeof(line)) {
        ssize_t n = read(client_fd, line + pos, 1);
        if (n <= 0) {
            if (n < 0 && errno == EINTR) {
                continue;
            }
            close(client_fd);
            return;
        }
        if (line[pos] == '\n') {
            break;
        }
        pos++;
    }
    line[pos] = '\0';

    char mode[32] = {0};
    char iface_name[64] = {0};
    char cidr[64] = {0};
    char qemu_sock[256] = {0};
    char helper_sock[256] = {0};

    (void)json_get_string(line, "mode", mode, sizeof(mode));
    (void)json_get_string(line, "interface", iface_name, sizeof(iface_name));
    (void)json_get_string(line, "cidr", cidr, sizeof(cidr));
    (void)json_get_string(line, "qemuSocketPath", qemu_sock, sizeof(qemu_sock));
    (void)json_get_string(line, "helperSocketPath", helper_sock, sizeof(helper_sock));

    if (!validate_ipc_socket_path(qemu_sock, peer_uid) ||
        !validate_ipc_socket_path(helper_sock, peer_uid)) {
        json_send_error(client_fd, "invalid_path", "Socket path failed directory or ownership validation.");
        close(client_fd);
        return;
    }

    int dgram_fd = socket(AF_UNIX, SOCK_DGRAM, 0);
    if (dgram_fd < 0) {
        json_send_error(client_fd, "socket_failed", strerror(errno));
        close(client_fd);
        return;
    }

    int flags = fcntl(dgram_fd, F_GETFL, 0);
    if (flags >= 0) {
        fcntl(dgram_fd, F_SETFL, flags | O_NONBLOCK);
    }
    int buf_sz = 512 * 1024;
    setsockopt(dgram_fd, SOL_SOCKET, SO_SNDBUF, &buf_sz, sizeof(buf_sz));
    setsockopt(dgram_fd, SOL_SOCKET, SO_RCVBUF, &buf_sz, sizeof(buf_sz));

    unlink(helper_sock);
    struct sockaddr_un helper_addr;
    memset(&helper_addr, 0, sizeof(helper_addr));
    helper_addr.sun_family = AF_UNIX;
    snprintf(helper_addr.sun_path, sizeof(helper_addr.sun_path), "%s", helper_sock);
    if (bind(dgram_fd, (struct sockaddr *)&helper_addr, sizeof(helper_addr)) != 0) {
        json_send_error(client_fd, "bind_failed", strerror(errno));
        close(dgram_fd);
        close(client_fd);
        return;
    }
    (void)chown(helper_sock, peer_uid, peer_gid);
    (void)chmod(helper_sock, 0600);

    HelperSession *session = (HelperSession *)calloc(1, sizeof(HelperSession));
    if (!session) {
        unlink(helper_sock);
        close(dgram_fd);
        close(client_fd);
        return;
    }
    session->client_fd = client_fd;
    session->dgram_fd = dgram_fd;
    snprintf(session->helper_sock_path, sizeof(session->helper_sock_path), "%s", helper_sock);
    memset(&session->qemu_addr, 0, sizeof(session->qemu_addr));
    session->qemu_addr.sun_family = AF_UNIX;
    snprintf(session->qemu_addr.sun_path, sizeof(session->qemu_addr.sun_path), "%s", qemu_sock);
    session->qemu_addr_len = (socklen_t)sizeof(session->qemu_addr);
    session->max_pkt_size = 1514;
    session->mock_loopback = mock_loopback;
    session->queue = dispatch_queue_create("com.classicmac.nethelper.session", DISPATCH_QUEUE_SERIAL);

    if (!mock_loopback) {
        operating_modes_t op_mode = VMNET_SHARED_MODE;
        if (strcmp(mode, "bridged") == 0) {
            op_mode = VMNET_BRIDGED_MODE;
        } else if (strcmp(mode, "host") == 0) {
            op_mode = VMNET_HOST_MODE;
        }

        xpc_object_t desc = xpc_dictionary_create(NULL, NULL, 0);
        xpc_dictionary_set_uint64(desc, vmnet_operation_mode_key, (uint64_t)op_mode);
        xpc_dictionary_set_bool(desc, vmnet_allocate_mac_address_key, false);

        if (op_mode == VMNET_BRIDGED_MODE) {
            if (iface_name[0] == '\0') {
                xpc_release(desc);
                json_send_error(client_fd, "missing_interface", "Bridged mode requires a host BSD interface name.");
                close_session(session);
                return;
            }
            xpc_dictionary_set_string(desc, vmnet_shared_interface_name_key, iface_name);
        } else if (cidr[0] != '\0') {
            char start_ip[INET_ADDRSTRLEN] = {0};
            char end_ip[INET_ADDRSTRLEN] = {0};
            char mask_ip[INET_ADDRSTRLEN] = {0};
            if (!parse_cidr_v4(cidr, start_ip, sizeof(start_ip),
                               end_ip, sizeof(end_ip),
                               mask_ip, sizeof(mask_ip))) {
                xpc_release(desc);
                json_send_error(client_fd, "invalid_cidr", "Invalid IPv4 CIDR subnet.");
                close_session(session);
                return;
            }
            xpc_dictionary_set_string(desc, vmnet_start_address_key, start_ip);
            xpc_dictionary_set_string(desc, vmnet_end_address_key, end_ip);
            xpc_dictionary_set_string(desc, vmnet_subnet_mask_key, mask_ip);
        }

        __block vmnet_return_t start_status = VMNET_FAILURE;
        __block size_t mtu = 1500;
        __block size_t max_pkt = 1514;
        dispatch_semaphore_t started = dispatch_semaphore_create(0);

        interface_ref iface = vmnet_start_interface(desc, session->queue,
            ^(vmnet_return_t status, xpc_object_t interface_param) {
                start_status = status;
                if (status == VMNET_SUCCESS && interface_param) {
                    uint64_t m = xpc_dictionary_get_uint64(interface_param, vmnet_mtu_key);
                    uint64_t p = xpc_dictionary_get_uint64(interface_param, vmnet_max_packet_size_key);
                    if (m > 0) {
                        mtu = (size_t)m;
                    }
                    if (p > 0) {
                        max_pkt = (size_t)p;
                    }
                }
                dispatch_semaphore_signal(started);
            });
        xpc_release(desc);

        dispatch_semaphore_wait(started, dispatch_time(DISPATCH_TIME_NOW, 10 * NSEC_PER_SEC));
        dispatch_release(started);

        if (!iface || start_status != VMNET_SUCCESS) {
            if (iface) {
                session->iface = iface;
            }
            char err_msg[256];
            snprintf(err_msg, sizeof(err_msg),
                     "vmnet_start_interface failed with code %d (com.apple.vm.networking entitlement or root helper required).",
                     (int)start_status);
            json_send_error(client_fd, "vmnet_start_failed", err_msg);
            close_session(session);
            return;
        }

        session->iface = iface;
        session->max_pkt_size = max_pkt;

        vmnet_interface_set_event_callback(iface, VMNET_INTERFACE_PACKETS_AVAILABLE, session->queue,
            ^(interface_event_t event_mask, xpc_object_t event) {
                (void)event;
                if (event_mask & VMNET_INTERFACE_PACKETS_AVAILABLE) {
                    handle_vmnet_packets(session);
                }
            });

        char resp[256];
        snprintf(resp, sizeof(resp),
                 "{\"ok\":true,\"mockLoopback\":false,\"mtu\":%zu,\"maxPacketSize\":%zu}\n",
                 mtu, max_pkt);
        (void)json_write_line(client_fd, resp);
    } else {
        (void)json_write_line(client_fd,
                              "{\"ok\":true,\"mockLoopback\":true,\"mtu\":1500,\"maxPacketSize\":1514}\n");
    }

    session->dgram_read_src = dispatch_source_create(DISPATCH_SOURCE_TYPE_READ, (uintptr_t)dgram_fd, 0, session->queue);
    dispatch_source_set_event_handler(session->dgram_read_src, ^{
        handle_dgram_readable(session);
    });
    dispatch_resume(session->dgram_read_src);

    int ctrl_flags = fcntl(client_fd, F_GETFL, 0);
    if (ctrl_flags >= 0) {
        fcntl(client_fd, F_SETFL, ctrl_flags | O_NONBLOCK);
    }
    session->ctrl_read_src = dispatch_source_create(DISPATCH_SOURCE_TYPE_READ, (uintptr_t)client_fd, 0, session->queue);
    dispatch_source_set_event_handler(session->ctrl_read_src, ^{
        char cmd_buf[512];
        ssize_t rn = read(client_fd, cmd_buf, sizeof(cmd_buf) - 1);
        if (rn == 0 || (rn < 0 && errno != EAGAIN && errno != EWOULDBLOCK && errno != EINTR)) {
            close_session(session);
            return;
        }
        if (rn > 0) {
            cmd_buf[rn] = '\0';
            if (strstr(cmd_buf, "\"stats\"") != NULL) {
                char stats_resp[256];
                snprintf(stats_resp, sizeof(stats_resp),
                         "{\"ok\":true,\"packetsRx\":%llu,\"packetsTx\":%llu}\n",
                         (unsigned long long)session->packets_rx,
                         (unsigned long long)session->packets_tx);
                (void)json_write_line(client_fd, stats_resp);
            }
        }
    });
    dispatch_resume(session->ctrl_read_src);
}

static int listen_on_custom_socket(const char *path) {
    int fd = socket(AF_UNIX, SOCK_STREAM, 0);
    if (fd < 0) {
        return -1;
    }
    unlink(path);
    struct sockaddr_un addr;
    memset(&addr, 0, sizeof(addr));
    addr.sun_family = AF_UNIX;
    if (strlen(path) >= sizeof(addr.sun_path)) {
        close(fd);
        return -1;
    }
    snprintf(addr.sun_path, sizeof(addr.sun_path), "%s", path);
    if (bind(fd, (struct sockaddr *)&addr, sizeof(addr)) != 0 || listen(fd, 16) != 0) {
        close(fd);
        return -1;
    }
    chmod(path, 0600);
    return fd;
}

int main(int argc, char **argv) {
    const char *custom_socket = NULL;
    bool mock_loopback = false;

    for (int i = 1; i < argc; i++) {
        if (strcmp(argv[i], "--socket") == 0 && i + 1 < argc) {
            custom_socket = argv[++i];
        } else if (strcmp(argv[i], "--mock-loopback") == 0) {
            mock_loopback = true;
        } else if (strcmp(argv[i], "--version") == 0) {
            printf("ClassicMacNetHelper 1.0\n");
            return 0;
        }
    }

    signal(SIGPIPE, SIG_IGN);

    int listen_fd = -1;
    if (custom_socket) {
        listen_fd = listen_on_custom_socket(custom_socket);
        if (listen_fd < 0) {
            fprintf(stderr, "[nethelper] failed to bind/listen on %s: %s\n", custom_socket, strerror(errno));
            return 1;
        }
    } else {
        int *fds = NULL;
        size_t cnt = 0;
        int rc = launch_activate_socket("Listeners", &fds, &cnt);
        if (rc != 0 || !fds || cnt == 0) {
            fprintf(stderr, "[nethelper] launch_activate_socket(Listeners) failed (%d: %s). Pass --socket <path> for standalone execution.\n",
                    rc, strerror(rc));
            return 1;
        }
        listen_fd = fds[0];
        for (size_t i = 1; i < cnt; i++) {
            close(fds[i]);
        }
        free(fds);
    }

    dispatch_queue_t accept_queue = dispatch_queue_create("com.classicmac.nethelper.accept", DISPATCH_QUEUE_SERIAL);
    dispatch_source_t accept_src = dispatch_source_create(DISPATCH_SOURCE_TYPE_READ, (uintptr_t)listen_fd, 0, accept_queue);
    dispatch_source_set_event_handler(accept_src, ^{
        struct sockaddr_un peer;
        socklen_t peer_len = sizeof(peer);
        int client_fd = accept(listen_fd, (struct sockaddr *)&peer, &peer_len);
        if (client_fd >= 0) {
            struct timeval rcv_tv = { .tv_sec = 5, .tv_usec = 0 };
            setsockopt(client_fd, SOL_SOCKET, SO_RCVTIMEO, &rcv_tv, sizeof(rcv_tv));
            dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
                serve_client(client_fd, mock_loopback);
            });
        }
    });
    dispatch_resume(accept_src);

    dispatch_main();
    return 0;
}
