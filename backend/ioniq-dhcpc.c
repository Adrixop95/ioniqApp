/*
 * ioniq-dhcpc.c - Minimal static RFC 2131 DHCPv4 client for Gen5W_L (Linux 4.1).
 *
 * Built-in fallback when neither sinon-busybox nor system udhcpc is available
 * (e.g. modern Rust SINON v1.0+ installs where /bin/busybox lacks udhcpc).
 *
 * Uses AF_PACKET / SOCK_DGRAM / ETH_P_IP to send and receive raw IPv4+UDP DHCP
 * frames on an unconfigured interface (0.0.0.0), validates xid, chaddr, and
 * RFC 2131 magic cookie 0x63825363, invokes udhcpc.script with standard udhcpc
 * environment variables (interface, ip, subnet, mask, router, dns, lease), and
 * supports background lease renewal (-b) and SIGTERM release (-R).
 */
#define _GNU_SOURCE

#include <arpa/inet.h>
#include <errno.h>
#include <fcntl.h>
#include <netinet/in.h>
#include <poll.h>
#include <signal.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/ioctl.h>
#include <sys/socket.h>
#include <sys/stat.h>
#include <sys/types.h>
#include <sys/wait.h>
#include <time.h>
#include <unistd.h>

#ifdef __linux__
#include <linux/if_ether.h>
#include <linux/if_packet.h>
#include <net/if.h>
#endif

#define DHCP_SERVER_PORT 67
#define DHCP_CLIENT_PORT 68
#define DHCP_MAGIC_COOKIE 0x63825363u

#define BOOTREQUEST 1
#define BOOTREPLY   2

#define DHCPDISCOVER 1
#define DHCPOFFER    2
#define DHCPREQUEST  3
#define DHCPDECLINE  4
#define DHCPACK      5
#define DHCPNAK      6
#define DHCPRELEASE  7

#define OPT_PAD          0
#define OPT_SUBNET_MASK  1
#define OPT_ROUTER       3
#define OPT_DNS          6
#define OPT_HOSTNAME     12
#define OPT_REQUESTED_IP 50
#define OPT_LEASE_TIME   51
#define OPT_MSG_TYPE     53
#define OPT_SERVER_ID    54
#define OPT_PARAM_REQ    55
#define OPT_RENEWAL_T1   58
#define OPT_REBIND_T2    59
#define OPT_CLIENT_ID    61
#define OPT_END          255

#define DHCP_FIXED_LEN 240 /* 236-byte BOOTP header + 4-byte magic cookie */
#define DHCP_MIN_PKT   300 /* RFC 2131 minimum BOOTP/DHCP payload size */
#define DHCP_MAX_PKT   1500
#define MAX_ROUTERS    4
#define MAX_DNS        4

typedef struct __attribute__((packed)) {
    uint8_t  ver_ihl;
    uint8_t  tos;
    uint16_t tot_len;
    uint16_t id;
    uint16_t frag_off;
    uint8_t  ttl;
    uint8_t  proto;
    uint16_t check;
    uint32_t saddr;
    uint32_t daddr;
} Ip4Hdr;

typedef struct __attribute__((packed)) {
    uint16_t sport;
    uint16_t dport;
    uint16_t len;
    uint16_t check;
} UdpHdr;

typedef struct __attribute__((packed)) {
    uint8_t  op;
    uint8_t  htype;
    uint8_t  hlen;
    uint8_t  hops;
    uint32_t xid;
    uint16_t secs;
    uint16_t flags;
    uint32_t ciaddr;
    uint32_t yiaddr;
    uint32_t siaddr;
    uint32_t giaddr;
    uint8_t  chaddr[16];
    uint8_t  sname[64];
    uint8_t  file[128];
    uint32_t magic;
} DhcpHdr;

typedef struct {
    uint8_t  msg_type;
    uint32_t yiaddr;      /* network byte order */
    uint32_t server_id;   /* network byte order */
    uint32_t subnet_mask; /* network byte order */
    int      has_subnet;
    uint32_t routers[MAX_ROUTERS];
    int      num_routers;
    uint32_t dns[MAX_DNS];
    int      num_dns;
    uint32_t lease_s;     /* host byte order */
    uint32_t t1_s;        /* host byte order */
    uint32_t t2_s;        /* host byte order */
} DhcpLease;

#ifdef __linux__
static volatile sig_atomic_t g_stop = 0;

static void on_term_sig(int sig) {
    (void)sig;
    g_stop = 1;
}
#endif

static uint16_t inet_checksum_words(const uint8_t *data, size_t len, uint32_t acc) {
    size_t i = 0;
    while (i + 1 < len) {
        acc += ((uint32_t)data[i] << 8) | (uint32_t)data[i + 1];
        i += 2;
    }
    if (i < len) {
        acc += (uint32_t)data[i] << 8;
    }
    while (acc >> 16) {
        acc = (acc & 0xffffu) + (acc >> 16);
    }
    return (uint16_t)(~acc & 0xffffu);
}

static uint16_t ipv4_checksum(const Ip4Hdr *ip) {
    return inet_checksum_words((const uint8_t *)ip, sizeof(Ip4Hdr), 0);
}

static uint16_t udp4_checksum(uint32_t saddr, uint32_t daddr, const uint8_t *udp_pkt, size_t udp_len) {
    uint8_t pseudo[12];
    memcpy(pseudo + 0, &saddr, 4);
    memcpy(pseudo + 4, &daddr, 4);
    pseudo[8] = 0;
    pseudo[9] = IPPROTO_UDP;
    pseudo[10] = (uint8_t)((udp_len >> 8) & 0xffu);
    pseudo[11] = (uint8_t)(udp_len & 0xffu);

    uint32_t acc = 0;
    for (size_t i = 0; i < 12; i += 2) {
        acc += ((uint32_t)pseudo[i] << 8) | (uint32_t)pseudo[i + 1];
    }
    uint16_t c = inet_checksum_words(udp_pkt, udp_len, acc);
    return (c == 0) ? 0xffffu : c;
}

static int mask_to_cidr(uint32_t mask_be) {
    uint32_t m = ntohl(mask_be);
    int bits = 0;
    int seen_zero = 0;
    for (int i = 31; i >= 0; i--) {
        if ((m >> i) & 1u) {
            if (seen_zero) return 24; /* non-contiguous mask fallback */
            bits++;
        } else {
            seen_zero = 1;
        }
    }
    return bits;
}

static void ip4_to_str(uint32_t addr_be, char *buf, size_t cap) {
    struct in_addr a;
    a.s_addr = addr_be;
    if (!inet_ntop(AF_INET, &a, buf, (socklen_t)cap)) {
        if (cap > 0) buf[0] = '\0';
    }
}

static size_t build_dhcp_payload(uint8_t *out, size_t out_cap,
                                 uint8_t msg_type, uint32_t xid,
                                 const uint8_t mac[6], uint16_t flags_be,
                                 uint32_t ciaddr_be, uint32_t req_ip_be,
                                 uint32_t server_id_be) {
    if (out_cap < DHCP_MIN_PKT) return 0;
    memset(out, 0, out_cap);

    DhcpHdr *h = (DhcpHdr *)out;
    h->op = BOOTREQUEST;
    h->htype = 1;
    h->hlen = 6;
    h->hops = 0;
    h->xid = htonl(xid);
    h->secs = 0;
    h->flags = flags_be;
    h->ciaddr = ciaddr_be;
    memcpy(h->chaddr, mac, 6);
    h->magic = htonl(DHCP_MAGIC_COOKIE);

    size_t p = sizeof(DhcpHdr);
    /* Option 53: DHCP Message Type */
    out[p++] = OPT_MSG_TYPE;
    out[p++] = 1;
    out[p++] = msg_type;

    /* Option 61: Client Identifier (type 1 + MAC) */
    out[p++] = OPT_CLIENT_ID;
    out[p++] = 7;
    out[p++] = 1;
    memcpy(out + p, mac, 6);
    p += 6;

    /* Option 12: Hostname */
    static const char host[] = "gen5w";
    out[p++] = OPT_HOSTNAME;
    out[p++] = (uint8_t)(sizeof(host) - 1);
    memcpy(out + p, host, sizeof(host) - 1);
    p += sizeof(host) - 1;

    if (msg_type == DHCPREQUEST && req_ip_be != 0 && ciaddr_be == 0) {
        out[p++] = OPT_REQUESTED_IP;
        out[p++] = 4;
        memcpy(out + p, &req_ip_be, 4);
        p += 4;
    }

    if (server_id_be != 0 &&
        ((msg_type == DHCPREQUEST && ciaddr_be == 0) || msg_type == DHCPRELEASE)) {
        out[p++] = OPT_SERVER_ID;
        out[p++] = 4;
        memcpy(out + p, &server_id_be, 4);
        p += 4;
    }

    if (msg_type == DHCPDISCOVER || msg_type == DHCPREQUEST) {
        static const uint8_t prl[] = {
            OPT_SUBNET_MASK, OPT_ROUTER, OPT_DNS, OPT_LEASE_TIME, OPT_RENEWAL_T1, OPT_REBIND_T2
        };
        out[p++] = OPT_PARAM_REQ;
        out[p++] = (uint8_t)sizeof(prl);
        memcpy(out + p, prl, sizeof(prl));
        p += sizeof(prl);
    }

    out[p++] = OPT_END;
    if (p < DHCP_MIN_PKT) p = DHCP_MIN_PKT;
    return p;
}

static size_t build_ip4_udp_frame(uint8_t *frame, size_t frame_cap,
                                  uint32_t saddr_be, uint32_t daddr_be,
                                  uint16_t sport, uint16_t dport,
                                  const uint8_t *payload, size_t payload_len) {
    size_t udp_len = sizeof(UdpHdr) + payload_len;
    size_t tot_len = sizeof(Ip4Hdr) + udp_len;
    if (tot_len > frame_cap || tot_len > 65535) return 0;

    Ip4Hdr *ip = (Ip4Hdr *)frame;
    memset(ip, 0, sizeof(Ip4Hdr));
    ip->ver_ihl = 0x45;
    ip->tos = 0;
    ip->tot_len = htons((uint16_t)tot_len);
    ip->id = htons((uint16_t)(getpid() & 0xffff));
    ip->frag_off = 0;
    ip->ttl = 64;
    ip->proto = IPPROTO_UDP;
    ip->saddr = saddr_be;
    ip->daddr = daddr_be;
    ip->check = htons(ipv4_checksum(ip));

    UdpHdr *udp = (UdpHdr *)(frame + sizeof(Ip4Hdr));
    udp->sport = htons(sport);
    udp->dport = htons(dport);
    udp->len = htons((uint16_t)udp_len);
    udp->check = 0;

    memcpy(frame + sizeof(Ip4Hdr) + sizeof(UdpHdr), payload, payload_len);
    udp->check = htons(udp4_checksum(saddr_be, daddr_be, (const uint8_t *)udp, udp_len));
    return tot_len;
}

/* Parse a raw IPv4+UDP+DHCP packet and validate xid, MAC, and magic cookie.
 * Returns 1 on valid DHCP reply for our transaction, 0 otherwise. */
static int parse_ip4_udp_dhcp(const uint8_t *pkt, size_t pkt_len,
                              uint32_t expected_xid, const uint8_t expected_mac[6],
                              DhcpLease *out) {
    if (!pkt || !out || pkt_len < sizeof(Ip4Hdr) + sizeof(UdpHdr) + sizeof(DhcpHdr)) return 0;

    const Ip4Hdr *ip = (const Ip4Hdr *)pkt;
    if ((ip->ver_ihl >> 4) != 4) return 0;
    size_t ihl = (size_t)(ip->ver_ihl & 0x0fu) * 4u;
    if (ihl < sizeof(Ip4Hdr) || ihl + sizeof(UdpHdr) + sizeof(DhcpHdr) > pkt_len) return 0;
    if (ip->proto != IPPROTO_UDP) return 0;
    /* Ignore fragmented IPv4 packets */
    if ((ntohs(ip->frag_off) & 0x3fffu) != 0) return 0;
    size_t ip_tot = (size_t)ntohs(ip->tot_len);
    if (ip_tot < ihl + sizeof(UdpHdr) + sizeof(DhcpHdr) || ip_tot > pkt_len) return 0;

    const UdpHdr *udp = (const UdpHdr *)(pkt + ihl);
    if (ntohs(udp->sport) != DHCP_SERVER_PORT || ntohs(udp->dport) != DHCP_CLIENT_PORT) return 0;
    size_t udp_len = (size_t)ntohs(udp->len);
    if (udp_len < sizeof(UdpHdr) + sizeof(DhcpHdr) || ihl + udp_len > ip_tot) return 0;

    const uint8_t *dhcp_buf = pkt + ihl + sizeof(UdpHdr);
    size_t dhcp_len = udp_len - sizeof(UdpHdr);
    const DhcpHdr *dh = (const DhcpHdr *)dhcp_buf;

    if (dh->op != BOOTREPLY) return 0;
    if (dh->htype != 1 || dh->hlen != 6) return 0;
    if (ntohl(dh->xid) != expected_xid) return 0;
    if (memcmp(dh->chaddr, expected_mac, 6) != 0) return 0;
    if (ntohl(dh->magic) != DHCP_MAGIC_COOKIE) return 0;

    memset(out, 0, sizeof(*out));
    out->yiaddr = dh->yiaddr;
    out->server_id = dh->siaddr ? dh->siaddr : ip->saddr;

    size_t p = sizeof(DhcpHdr);
    while (p < dhcp_len) {
        uint8_t code = dhcp_buf[p++];
        if (code == OPT_PAD) continue;
        if (code == OPT_END) break;
        if (p >= dhcp_len) return 0; /* truncated option length */
        uint8_t olen = dhcp_buf[p++];
        if (p + olen > dhcp_len) return 0; /* truncated option value */

        const uint8_t *val = dhcp_buf + p;
        switch (code) {
            case OPT_MSG_TYPE:
                if (olen == 1) out->msg_type = val[0];
                break;
            case OPT_SUBNET_MASK:
                if (olen == 4) {
                    memcpy(&out->subnet_mask, val, 4);
                    out->has_subnet = 1;
                }
                break;
            case OPT_SERVER_ID:
                if (olen == 4) memcpy(&out->server_id, val, 4);
                break;
            case OPT_LEASE_TIME:
                if (olen == 4) {
                    uint32_t v = 0;
                    memcpy(&v, val, 4);
                    out->lease_s = ntohl(v);
                }
                break;
            case OPT_RENEWAL_T1:
                if (olen == 4) {
                    uint32_t v = 0;
                    memcpy(&v, val, 4);
                    out->t1_s = ntohl(v);
                }
                break;
            case OPT_REBIND_T2:
                if (olen == 4) {
                    uint32_t v = 0;
                    memcpy(&v, val, 4);
                    out->t2_s = ntohl(v);
                }
                break;
            case OPT_ROUTER:
                for (size_t off = 0; off + 4 <= olen && out->num_routers < MAX_ROUTERS; off += 4) {
                    memcpy(&out->routers[out->num_routers++], val + off, 4);
                }
                break;
            case OPT_DNS:
                for (size_t off = 0; off + 4 <= olen && out->num_dns < MAX_DNS; off += 4) {
                    memcpy(&out->dns[out->num_dns++], val + off, 4);
                }
                break;
            default:
                break;
        }
        p += olen;
    }

    if (out->msg_type == 0) return 0;
    return 1;
}

static int run_hook_script(const char *script, const char *iface, const char *event, const DhcpLease *lease) {
    if (!script || !*script) return 0;
    pid_t pid = fork();
    if (pid < 0) return -1;
    if (pid == 0) {
        setenv("interface", iface ? iface : "", 1);
        unsetenv("ip");
        unsetenv("subnet");
        unsetenv("mask");
        unsetenv("router");
        unsetenv("dns");
        unsetenv("lease");

        if (lease && (strcmp(event, "bound") == 0 || strcmp(event, "renew") == 0)) {
            char ip_s[32], sub_s[32], mask_s[16], lease_s[32];
            char routers_s[128] = "";
            char dns_s[128] = "";

            ip4_to_str(lease->yiaddr, ip_s, sizeof(ip_s));
            setenv("ip", ip_s, 1);

            uint32_t m = lease->has_subnet ? lease->subnet_mask : htonl(0xffffff00u);
            ip4_to_str(m, sub_s, sizeof(sub_s));
            snprintf(mask_s, sizeof(mask_s), "%d", mask_to_cidr(m));
            setenv("subnet", sub_s, 1);
            setenv("mask", mask_s, 1);

            for (int i = 0; i < lease->num_routers; i++) {
                char r[32];
                ip4_to_str(lease->routers[i], r, sizeof(r));
                if (routers_s[0]) strncat(routers_s, " ", sizeof(routers_s) - strlen(routers_s) - 1);
                strncat(routers_s, r, sizeof(routers_s) - strlen(routers_s) - 1);
            }
            if (routers_s[0]) setenv("router", routers_s, 1);

            for (int i = 0; i < lease->num_dns; i++) {
                char d[32];
                ip4_to_str(lease->dns[i], d, sizeof(d));
                if (dns_s[0]) strncat(dns_s, " ", sizeof(dns_s) - strlen(dns_s) - 1);
                strncat(dns_s, d, sizeof(dns_s) - strlen(dns_s) - 1);
            }
            if (dns_s[0]) setenv("dns", dns_s, 1);

            uint32_t ls = lease->lease_s ? lease->lease_s : 3600u;
            snprintf(lease_s, sizeof(lease_s), "%u", ls);
            setenv("lease", lease_s, 1);
        }

        char *argv[] = { (char *)script, (char *)event, NULL };
        execv(script, argv);
        char *sh_argv[] = { "/bin/sh", (char *)script, (char *)event, NULL };
        execv("/bin/sh", sh_argv);
        _exit(127);
    }

    int st = 0;
    while (waitpid(pid, &st, 0) < 0 && errno == EINTR) {}
    return (WIFEXITED(st) && WEXITSTATUS(st) == 0) ? 0 : -1;
}

#ifdef __linux__
static void write_pidfile(const char *pidfile) {
    if (!pidfile || !*pidfile) return;
    int fd = open(pidfile, O_WRONLY | O_CREAT | O_TRUNC, 0644);
    if (fd < 0) return;
    char buf[32];
    int n = snprintf(buf, sizeof(buf), "%ld\n", (long)getpid());
    if (n > 0) {
        ssize_t unused = write(fd, buf, (size_t)n);
        (void)unused;
    }
    close(fd);
}

static uint32_t gen_xid(const uint8_t mac[6]) {
    uint32_t x = 0;
    int fd = open("/dev/urandom", O_RDONLY);
    if (fd >= 0) {
        ssize_t n = read(fd, &x, sizeof(x));
        close(fd);
        if (n == (ssize_t)sizeof(x) && x != 0) return x;
    }
    struct timespec ts;
    clock_gettime(CLOCK_MONOTONIC, &ts);
    x = (uint32_t)ts.tv_nsec ^ ((uint32_t)ts.tv_sec << 11) ^ ((uint32_t)getpid() << 16);
    x ^= ((uint32_t)mac[2] << 24) | ((uint32_t)mac[3] << 16) | ((uint32_t)mac[4] << 8) | mac[5];
    return x ? x : 0x1a2b3c4du;
}

static int64_t mono_ms(void) {
    struct timespec ts;
    if (clock_gettime(CLOCK_MONOTONIC, &ts) != 0) return 0;
    return (int64_t)ts.tv_sec * 1000 + (int64_t)(ts.tv_nsec / 1000000);
}

static int get_iface_info(const char *iface, int *ifindex_out, uint8_t mac_out[6]) {
    int fd = socket(AF_INET, SOCK_DGRAM, 0);
    if (fd < 0) return -1;
    struct ifreq ifr;
    memset(&ifr, 0, sizeof(ifr));
    strncpy(ifr.ifr_name, iface, IFNAMSIZ - 1);
    if (ioctl(fd, SIOCGIFINDEX, &ifr) < 0) {
        close(fd);
        return -1;
    }
    *ifindex_out = ifr.ifr_ifindex;

    memset(&ifr, 0, sizeof(ifr));
    strncpy(ifr.ifr_name, iface, IFNAMSIZ - 1);
    if (ioctl(fd, SIOCGIFHWADDR, &ifr) < 0) {
        close(fd);
        return -1;
    }
    memcpy(mac_out, ifr.ifr_hwaddr.sa_data, 6);
    close(fd);
    return 0;
}

static int open_dhcp_socket(int ifindex) {
    int fd = socket(AF_PACKET, SOCK_DGRAM, htons(ETH_P_IP));
    if (fd < 0) return -1;

    struct sockaddr_ll sll;
    memset(&sll, 0, sizeof(sll));
    sll.sll_family = AF_PACKET;
    sll.sll_protocol = htons(ETH_P_IP);
    sll.sll_ifindex = ifindex;
    if (bind(fd, (struct sockaddr *)&sll, sizeof(sll)) < 0) {
        close(fd);
        return -1;
    }
    return fd;
}

static int send_dhcp_raw(int sockfd, int ifindex, const uint8_t *frame, size_t len) {
    struct sockaddr_ll dst;
    memset(&dst, 0, sizeof(dst));
    dst.sll_family = AF_PACKET;
    dst.sll_protocol = htons(ETH_P_IP);
    dst.sll_ifindex = ifindex;
    dst.sll_halen = 6;
    memset(dst.sll_addr, 0xff, 6);
    ssize_t n = sendto(sockfd, frame, len, 0, (struct sockaddr *)&dst, sizeof(dst));
    return (n == (ssize_t)len) ? 0 : -1;
}

static int wait_dhcp_reply(int sockfd, uint32_t xid, const uint8_t mac[6],
                           uint8_t want_type, int timeout_ms, DhcpLease *out) {
    int64_t end_ms = mono_ms() + timeout_ms;
    uint8_t buf[DHCP_MAX_PKT];

    while (!g_stop) {
        int64_t rem = end_ms - mono_ms();
        if (rem <= 0) return 0;
        struct pollfd pfd;
        pfd.fd = sockfd;
        pfd.events = POLLIN;
        int rc = poll(&pfd, 1, (int)(rem > 500 ? 500 : rem));
        if (rc < 0) {
            if (errno == EINTR) continue;
            return -1;
        }
        if (rc == 0) continue;

        ssize_t n = recvfrom(sockfd, buf, sizeof(buf), 0, NULL, NULL);
        if (n <= 0) continue;

        DhcpLease parsed;
        if (!parse_ip4_udp_dhcp(buf, (size_t)n, xid, mac, &parsed)) continue;
        if (parsed.msg_type == DHCPNAK) {
            *out = parsed;
            return 2; /* explicit NAK */
        }
        if (parsed.msg_type == want_type && parsed.yiaddr != 0) {
            *out = parsed;
            return 1;
        }
    }
    return 0;
}

static int acquire_lease(int sockfd, int ifindex, const uint8_t mac[6],
                         int retries, int timeout_s, DhcpLease *lease_out) {
    uint8_t payload[600];
    uint8_t frame[DHCP_MAX_PKT];
    uint32_t xid = gen_xid(mac);
    int tmo_ms = timeout_s * 1000;
    if (tmo_ms < 500) tmo_ms = 500;

    for (int attempt = 0; attempt < retries && !g_stop; attempt++) {
        uint16_t flags_be = (attempt >= 2) ? htons(0x8000u) : 0;
        size_t plen = build_dhcp_payload(payload, sizeof(payload), DHCPDISCOVER, xid, mac,
                                         flags_be, 0, 0, 0);
        size_t flen = build_ip4_udp_frame(frame, sizeof(frame), 0, 0xffffffffu,
                                          DHCP_CLIENT_PORT, DHCP_SERVER_PORT, payload, plen);
        if (flen == 0 || send_dhcp_raw(sockfd, ifindex, frame, flen) != 0) continue;

        DhcpLease offer;
        int rc = wait_dhcp_reply(sockfd, xid, mac, DHCPOFFER, tmo_ms, &offer);
        if (rc != 1) continue;

        /* Request the offered lease (up to 2 tries on this offer) */
        for (int req_try = 0; req_try < 2 && !g_stop; req_try++) {
            plen = build_dhcp_payload(payload, sizeof(payload), DHCPREQUEST, xid, mac,
                                      flags_be, 0, offer.yiaddr, offer.server_id);
            flen = build_ip4_udp_frame(frame, sizeof(frame), 0, 0xffffffffu,
                                       DHCP_CLIENT_PORT, DHCP_SERVER_PORT, payload, plen);
            if (flen == 0 || send_dhcp_raw(sockfd, ifindex, frame, flen) != 0) break;

            DhcpLease ack;
            int arc = wait_dhcp_reply(sockfd, xid, mac, DHCPACK, tmo_ms, &ack);
            if (arc == 1) {
                if (!ack.has_subnet && offer.has_subnet) {
                    ack.subnet_mask = offer.subnet_mask;
                    ack.has_subnet = 1;
                }
                if (ack.num_routers == 0 && offer.num_routers > 0) {
                    memcpy(ack.routers, offer.routers, sizeof(offer.routers));
                    ack.num_routers = offer.num_routers;
                }
                if (ack.num_dns == 0 && offer.num_dns > 0) {
                    memcpy(ack.dns, offer.dns, sizeof(offer.dns));
                    ack.num_dns = offer.num_dns;
                }
                if (ack.lease_s == 0) ack.lease_s = offer.lease_s ? offer.lease_s : 3600u;
                *lease_out = ack;
                return 0;
            }
            if (arc == 2) break; /* NAK -> start fresh DISCOVER */
        }
        xid = gen_xid(mac);
    }
    return -1;
}

static int renew_lease(int sockfd, int ifindex, const uint8_t mac[6],
                       const DhcpLease *cur, DhcpLease *next_out) {
    uint8_t payload[600];
    uint8_t frame[DHCP_MAX_PKT];
    uint32_t xid = gen_xid(mac);

    for (int attempt = 0; attempt < 3 && !g_stop; attempt++) {
        uint32_t dst_ip = (attempt == 0 && cur->server_id != 0) ? cur->server_id : 0xffffffffu;
        size_t plen = build_dhcp_payload(payload, sizeof(payload), DHCPREQUEST, xid, mac,
                                         0, cur->yiaddr, 0, 0);
        size_t flen = build_ip4_udp_frame(frame, sizeof(frame), cur->yiaddr, dst_ip,
                                          DHCP_CLIENT_PORT, DHCP_SERVER_PORT, payload, plen);
        if (flen == 0 || send_dhcp_raw(sockfd, ifindex, frame, flen) != 0) continue;

        DhcpLease ack;
        int arc = wait_dhcp_reply(sockfd, xid, mac, DHCPACK, 3000, &ack);
        if (arc == 1) {
            if (ack.lease_s == 0) ack.lease_s = cur->lease_s ? cur->lease_s : 3600u;
            *next_out = ack;
            return 0;
        }
        if (arc == 2) return -2; /* NAK -> must rebind via DISCOVER */
    }
    return -1;
}

static void send_release(int sockfd, int ifindex, const uint8_t mac[6], const DhcpLease *cur) {
    if (!cur || cur->yiaddr == 0) return;
    uint8_t payload[600];
    uint8_t frame[DHCP_MAX_PKT];
    uint32_t xid = gen_xid(mac);
    size_t plen = build_dhcp_payload(payload, sizeof(payload), DHCPRELEASE, xid, mac,
                                     0, cur->yiaddr, 0, cur->server_id);
    uint32_t dst_ip = cur->server_id ? cur->server_id : 0xffffffffu;
    size_t flen = build_ip4_udp_frame(frame, sizeof(frame), cur->yiaddr, dst_ip,
                                      DHCP_CLIENT_PORT, DHCP_SERVER_PORT, payload, plen);
    if (flen > 0) (void)send_dhcp_raw(sockfd, ifindex, frame, flen);
}
#endif

static int run_selftest(void) {
    const uint8_t mac[6] = { 0x02, 0x11, 0x22, 0x33, 0x44, 0x55 };
    const uint32_t xid = 0xdeadbeefu;

    /* 1. Build DISCOVER + IPv4/UDP encapsulation and verify checksums + fields */
    uint8_t payload[600];
    uint8_t frame[DHCP_MAX_PKT];
    size_t plen = build_dhcp_payload(payload, sizeof(payload), DHCPDISCOVER, xid, mac, 0, 0, 0, 0);
    if (plen < DHCP_MIN_PKT) { fprintf(stderr, "selftest: discover too short\n"); return 1; }
    size_t flen = build_ip4_udp_frame(frame, sizeof(frame), 0, 0xffffffffu,
                                      DHCP_CLIENT_PORT, DHCP_SERVER_PORT, payload, plen);
    if (flen != sizeof(Ip4Hdr) + sizeof(UdpHdr) + plen) {
        fprintf(stderr, "selftest: bad discover frame len\n");
        return 1;
    }
    const Ip4Hdr *ip = (const Ip4Hdr *)frame;
    if (ipv4_checksum(ip) != 0) { fprintf(stderr, "selftest: bad IPv4 checksum\n"); return 1; }
    const DhcpHdr *dh = (const DhcpHdr *)(frame + sizeof(Ip4Hdr) + sizeof(UdpHdr));
    if (dh->op != BOOTREQUEST || ntohl(dh->xid) != xid || ntohl(dh->magic) != DHCP_MAGIC_COOKIE) {
        fprintf(stderr, "selftest: bad discover header\n");
        return 1;
    }

    /* 2. Build a synthetic DHCPACK reply with subnet, 2 routers, 2 DNS, lease, T1, T2 */
    uint8_t rep_dhcp[400];
    memset(rep_dhcp, 0, sizeof(rep_dhcp));
    DhcpHdr *rh = (DhcpHdr *)rep_dhcp;
    rh->op = BOOTREPLY;
    rh->htype = 1;
    rh->hlen = 6;
    rh->xid = htonl(xid);
    rh->yiaddr = inet_addr("192.168.68.142");
    rh->siaddr = inet_addr("192.168.68.1");
    memcpy(rh->chaddr, mac, 6);
    rh->magic = htonl(DHCP_MAGIC_COOKIE);

    size_t p = sizeof(DhcpHdr);
    rep_dhcp[p++] = OPT_MSG_TYPE;    rep_dhcp[p++] = 1; rep_dhcp[p++] = DHCPACK;
    rep_dhcp[p++] = OPT_PAD;
    rep_dhcp[p++] = OPT_SERVER_ID;   rep_dhcp[p++] = 4; { uint32_t v = inet_addr("192.168.68.1"); memcpy(rep_dhcp + p, &v, 4); p += 4; }
    rep_dhcp[p++] = OPT_SUBNET_MASK; rep_dhcp[p++] = 4; { uint32_t v = inet_addr("255.255.255.0"); memcpy(rep_dhcp + p, &v, 4); p += 4; }
    rep_dhcp[p++] = OPT_ROUTER;      rep_dhcp[p++] = 4; { uint32_t v = inet_addr("192.168.68.1"); memcpy(rep_dhcp + p, &v, 4); p += 4; }
    rep_dhcp[p++] = OPT_DNS;         rep_dhcp[p++] = 8; {
        uint32_t d1 = inet_addr("192.168.68.1"), d2 = inet_addr("1.1.1.1");
        memcpy(rep_dhcp + p, &d1, 4); memcpy(rep_dhcp + p + 4, &d2, 4); p += 8;
    }
    rep_dhcp[p++] = OPT_LEASE_TIME;  rep_dhcp[p++] = 4; { uint32_t v = htonl(7200); memcpy(rep_dhcp + p, &v, 4); p += 4; }
    rep_dhcp[p++] = OPT_RENEWAL_T1;  rep_dhcp[p++] = 4; { uint32_t v = htonl(3600); memcpy(rep_dhcp + p, &v, 4); p += 4; }
    rep_dhcp[p++] = OPT_END;
    if (p < DHCP_MIN_PKT) p = DHCP_MIN_PKT;

    uint8_t rep_frame[DHCP_MAX_PKT];
    size_t rflen = build_ip4_udp_frame(rep_frame, sizeof(rep_frame),
                                       inet_addr("192.168.68.1"), 0xffffffffu,
                                       DHCP_SERVER_PORT, DHCP_CLIENT_PORT, rep_dhcp, p);
    DhcpLease parsed;
    if (!parse_ip4_udp_dhcp(rep_frame, rflen, xid, mac, &parsed)) {
        fprintf(stderr, "selftest: failed to parse valid ACK\n");
        return 1;
    }
    if (parsed.msg_type != DHCPACK || parsed.yiaddr != inet_addr("192.168.68.142") ||
        !parsed.has_subnet || mask_to_cidr(parsed.subnet_mask) != 24 ||
        parsed.num_routers != 1 || parsed.routers[0] != inet_addr("192.168.68.1") ||
        parsed.num_dns != 2 || parsed.dns[1] != inet_addr("1.1.1.1") ||
        parsed.lease_s != 7200 || parsed.t1_s != 3600) {
        fprintf(stderr, "selftest: parsed ACK field mismatch\n");
        return 1;
    }

    /* 3. Negative tests: wrong xid, wrong MAC, bad magic cookie, truncated option */
    if (parse_ip4_udp_dhcp(rep_frame, rflen, xid ^ 1u, mac, &parsed)) {
        fprintf(stderr, "selftest: accepted wrong xid\n");
        return 1;
    }
    uint8_t bad_mac[6] = { 0x02, 0x11, 0x22, 0x33, 0x44, 0x99 };
    if (parse_ip4_udp_dhcp(rep_frame, rflen, xid, bad_mac, &parsed)) {
        fprintf(stderr, "selftest: accepted wrong mac\n");
        return 1;
    }
    uint8_t bad_cookie_frame[DHCP_MAX_PKT];
    memcpy(bad_cookie_frame, rep_frame, rflen);
    bad_cookie_frame[sizeof(Ip4Hdr) + sizeof(UdpHdr) + sizeof(DhcpHdr) - 1] ^= 0xff;
    if (parse_ip4_udp_dhcp(bad_cookie_frame, rflen, xid, mac, &parsed)) {
        fprintf(stderr, "selftest: accepted bad magic cookie\n");
        return 1;
    }
    if (parse_ip4_udp_dhcp(rep_frame, sizeof(Ip4Hdr) + sizeof(UdpHdr) + 10, xid, mac, &parsed)) {
        fprintf(stderr, "selftest: accepted truncated frame\n");
        return 1;
    }

    /* 4. Test CIDR calculations */
    if (mask_to_cidr(inet_addr("255.255.255.0")) != 24 ||
        mask_to_cidr(inet_addr("255.255.0.0")) != 16 ||
        mask_to_cidr(inet_addr("255.255.255.128")) != 25 ||
        mask_to_cidr(inet_addr("255.0.0.0")) != 8) {
        fprintf(stderr, "selftest: CIDR calculation failed\n");
        return 1;
    }

    /* 5. Test hook script environment contract (interface, ip, subnet, mask, router, dns, lease) */
    char tmpdir[] = "/tmp/iq-dhcpc-test-XXXXXX";
    if (!mkdtemp(tmpdir)) { fprintf(stderr, "selftest: mkdtemp failed\n"); return 1; }
    char script_path[256], out_path[256];
    snprintf(script_path, sizeof(script_path), "%s/hook.sh", tmpdir);
    snprintf(out_path, sizeof(out_path), "%s/env.out", tmpdir);
    FILE *sf = fopen(script_path, "w");
    if (!sf) { rmdir(tmpdir); return 1; }
    fprintf(sf, "#!/bin/sh\nprintf 'ev=%%s if=%%s ip=%%s sub=%%s mask=%%s rtr=%%s dns=%%s lease=%%s\\n' \"$1\" \"$interface\" \"${ip:-}\" \"${subnet:-}\" \"${mask:-}\" \"${router:-}\" \"${dns:-}\" \"${lease:-}\" > \"%s\"\n", out_path);
    fclose(sf);
    chmod(script_path, 0755);

    int hrc = run_hook_script(script_path, "wlan0", "bound", &parsed);
    char line[512] = "";
    FILE *of = fopen(out_path, "r");
    if (of) {
        (void)fgets(line, sizeof(line), of);
        fclose(of);
    }
    unlink(out_path);
    unlink(script_path);
    rmdir(tmpdir);
    if (hrc != 0 || strcmp(line, "ev=bound if=wlan0 ip=192.168.68.142 sub=255.255.255.0 mask=24 rtr=192.168.68.1 dns=192.168.68.1 1.1.1.1 lease=7200\n") != 0) {
        fprintf(stderr, "selftest: hook env mismatch: rc=%d got=[%s]\n", hrc, line);
        return 1;
    }

    printf("ioniq-dhcpc selftest: ok\n");
    return 0;
}

int main(int argc, char **argv) {
    const char *iface = "wlan0";
    const char *script = "/rw_data/ioniqapp/bin/udhcpc.script";
    const char *pidfile = NULL;
    int retries = 5;
    int timeout_s = 2;
    int background = 0;
    int release_on_exit = 0;

    for (int i = 1; i < argc; i++) {
        if (strcmp(argv[i], "--selftest") == 0) {
            return run_selftest();
        } else if (strcmp(argv[i], "-i") == 0 && i + 1 < argc) {
            iface = argv[++i];
        } else if (strcmp(argv[i], "-s") == 0 && i + 1 < argc) {
            script = argv[++i];
        } else if (strcmp(argv[i], "-p") == 0 && i + 1 < argc) {
            pidfile = argv[++i];
        } else if (strcmp(argv[i], "-t") == 0 && i + 1 < argc) {
            retries = atoi(argv[++i]);
            if (retries < 1) retries = 1;
            if (retries > 20) retries = 20;
        } else if (strcmp(argv[i], "-T") == 0 && i + 1 < argc) {
            timeout_s = atoi(argv[++i]);
            if (timeout_s < 1) timeout_s = 1;
            if (timeout_s > 15) timeout_s = 15;
        } else if (strcmp(argv[i], "-b") == 0) {
            background = 1;
        } else if (strcmp(argv[i], "-R") == 0) {
            release_on_exit = 1;
        } else {
            fprintf(stderr, "Usage: %s [-i iface] [-s script] [-p pidfile] [-t retries] [-T sec] [-b] [-R] [--selftest]\n", argv[0]);
            return 2;
        }
    }

#ifndef __linux__
    (void)iface; (void)script; (void)pidfile; (void)retries; (void)timeout_s;
    (void)background; (void)release_on_exit;
    fprintf(stderr, "ioniq-dhcpc: live AF_PACKET DHCPv4 requires Linux (use --selftest on host)\n");
    return 1;
#else
    signal(SIGTERM, on_term_sig);
    signal(SIGINT, on_term_sig);
    signal(SIGPIPE, SIG_IGN);

    int ifindex = 0;
    uint8_t mac[6];
    if (get_iface_info(iface, &ifindex, mac) != 0) {
        fprintf(stderr, "ioniq-dhcpc: cannot query interface %s: %s\n", iface, strerror(errno));
        return 1;
    }

    int sockfd = open_dhcp_socket(ifindex);
    if (sockfd < 0) {
        fprintf(stderr, "ioniq-dhcpc: cannot open AF_PACKET on %s: %s\n", iface, strerror(errno));
        return 1;
    }

    run_hook_script(script, iface, "deconfig", NULL);

    DhcpLease lease;
    if (acquire_lease(sockfd, ifindex, mac, retries, timeout_s, &lease) != 0) {
        fprintf(stderr, "ioniq-dhcpc: no DHCP lease on %s after %d tries\n", iface, retries);
        close(sockfd);
        return 1;
    }

    char ip_s[32];
    ip4_to_str(lease.yiaddr, ip_s, sizeof(ip_s));
    fprintf(stderr, "ioniq-dhcpc: bound %s on %s (lease %us)\n", ip_s, iface, lease.lease_s);
    run_hook_script(script, iface, "bound", &lease);

    if (background) {
        pid_t pid = fork();
        if (pid < 0) {
            close(sockfd);
            return 0;
        }
        if (pid > 0) {
            /* Lease is already configured on iface; parent returns immediately */
            close(sockfd);
            return 0;
        }
        setsid();
        int dn = open("/dev/null", O_RDWR);
        if (dn >= 0) {
            dup2(dn, STDIN_FILENO);
            dup2(dn, STDOUT_FILENO);
            dup2(dn, STDERR_FILENO);
            if (dn > 2) close(dn);
        }
    }

    write_pidfile(pidfile);

    /* Background lease renewal loop */
    while (!g_stop) {
        uint32_t wait_s = lease.t1_s ? lease.t1_s : (lease.lease_s / 2u);
        if (wait_s < 30u) wait_s = 30u;
        if (wait_s > 86400u) wait_s = 86400u;

        uint32_t slept = 0;
        while (slept < wait_s && !g_stop) {
            unsigned int chunk = (wait_s - slept > 5u) ? 5u : (unsigned int)(wait_s - slept);
            sleep(chunk);
            slept += chunk;
        }
        if (g_stop) break;

        DhcpLease next;
        int rrc = renew_lease(sockfd, ifindex, mac, &lease, &next);
        if (rrc == 0) {
            lease = next;
            run_hook_script(script, iface, "renew", &lease);
        } else {
            /* Fall back to full DISCOVER -> REQUEST */
            if (acquire_lease(sockfd, ifindex, mac, 3, 2, &next) == 0) {
                lease = next;
                run_hook_script(script, iface, "bound", &lease);
            }
        }
    }

    if (release_on_exit) {
        send_release(sockfd, ifindex, mac, &lease);
        run_hook_script(script, iface, "deconfig", NULL);
    }
    if (pidfile && *pidfile) unlink(pidfile);
    close(sockfd);
    return 0;
#endif
}
