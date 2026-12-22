#
# Image Mode (bootc) Air-Gapped OpenShift Bastion
#
# Default base image uses CentOS Stream 9 bootc for zero-entitlement builds and CI.
# To build on Red Hat Enterprise Linux 9 Image Mode, override BASE_IMAGE:
#   podman build --build-arg BASE_IMAGE=registry.redhat.io/rhel9/rhel-bootc:9.5 -t localhost/ocp-bastion-bootc:1.0.0 .
# For reproducible builds, pass the base image pinned by digest:
#   --build-arg BASE_IMAGE=quay.io/centos-bootc/centos-bootc@sha256:<digest>
#
# Security: ZERO secrets, vault passwords, pull secrets, or site-specific IPs are
# baked into this image. Runtime credentials and TLS material are generated on the
# bastion by ocp-bastion-firstboot.service into /etc/ocp-bastion/ (never in the image).
#
# Status: prototype. This image has not yet been built or booted (see README "Status").

ARG BASE_IMAGE=quay.io/centos-bootc/centos-bootc:stream9
FROM ${BASE_IMAGE}

LABEL org.opencontainers.image.title="ocp-bastion-bootc" \
      org.opencontainers.image.description="Immutable Image Mode (bootc) bastion for air-gapped OpenShift bare-metal deployments" \
      org.opencontainers.image.licenses="MIT-0" \
      io.openshift.airgap.architecture="unified-postgres-quadlets"

# Minimal host-layer packages: container runtime, firewalling, TLS reverse proxy,
# certificate generation (openssl), and air-gap image tooling.
# PXE (dnsmasq) runs in a container, so host dnsmasq/tftp-server are not installed.
RUN dnf -y install \
        firewalld \
        httpd \
        jq \
        mod_ssl \
        openssl \
        podman \
        python3 \
        rsync \
        skopeo && \
    dnf -y clean all && \
    rm -rf /var/cache/dnf /var/log/dnf*.log

# Declarative system users/groups (sysusers.d) and directory layout + permission fix-ups (tmpfiles.d).
COPY rootfs/usr/lib/sysusers.d/ocp-bastion.conf /usr/lib/sysusers.d/ocp-bastion.conf
COPY rootfs/usr/lib/tmpfiles.d/ocp-bastion.conf /usr/lib/tmpfiles.d/ocp-bastion.conf

# Vendor Quadlets live under /usr (immutable, always follow the image). Operators override
# or disable them with drop-ins under /etc/containers/systemd/, which wins over /usr/share.
COPY rootfs/usr/share/containers/systemd/ /usr/share/containers/systemd/

# First-boot oneshot (secrets, TLS, Quay config) and the optional runner units.
COPY rootfs/usr/lib/systemd/system/ocp-bastion-firstboot.service /usr/lib/systemd/system/ocp-bastion-firstboot.service
COPY rootfs/usr/lib/systemd/system/httpd.service.d/10-ocp-bastion-certs.conf /usr/lib/systemd/system/httpd.service.d/10-ocp-bastion-certs.conf
COPY rootfs/usr/lib/systemd/system/ocp-install-runner.service /usr/lib/systemd/system/ocp-install-runner.service
COPY rootfs/usr/lib/systemd/system/ocp-install-runner.path /usr/lib/systemd/system/ocp-install-runner.path
COPY rootfs/etc/sysconfig/ocp-install-runner /etc/sysconfig/ocp-install-runner

# Firewall service definition, PXE example config, and first-boot helpers/templates.
COPY rootfs/etc/firewalld/services/ocp-bastion.xml /etc/firewalld/services/ocp-bastion.xml
COPY rootfs/etc/ocp-bastion/pxe/pxe.conf.example /etc/ocp-bastion/pxe/pxe.conf.example
COPY rootfs/usr/local/share/ocp-bastion/ /usr/local/share/ocp-bastion/
COPY rootfs/usr/local/share/ocp-bastion/httpd/ocp-bastion-ui.conf /etc/httpd/conf.d/ocp-bastion-ui.conf
COPY rootfs/usr/local/share/ocp-bastion/httpd/00-ocp-bastion-listen.conf /etc/httpd/conf.d/00-ocp-bastion-listen.conf

RUN chmod 0755 /usr/local/share/ocp-bastion/scripts/init-firstboot-env.sh && \
    chmod 0644 /usr/share/containers/systemd/*.container \
               /usr/share/containers/systemd/*.network \
               /usr/share/containers/systemd/*.volume && \
    chmod 0600 /etc/sysconfig/ocp-install-runner && \
    systemd-sysusers /usr/lib/sysusers.d/ocp-bastion.conf && \
    install -d -m 0751 /etc/ocp-bastion && \
    install -d -m 0755 -o root -g metal-ui /etc/ocp-bastion/certs && \
    install -d -m 0750 -o root -g ocp-bastion-intake /etc/ocp-bastion/tokens && \
    install -d -m 0755 /etc/ocp-bastion/pxe /etc/ocp-bastion/disabled && \
    install -d -m 0750 /etc/ocp-bastion/valkey

# httpd serves only TLS on 443 through the vhost; drop the default plain-HTTP listener on port 80.
RUN sed -ri 's/^Listen 80\s*$/# Listen 80 disabled by ocp-bastion: TLS only (see conf.d\/00-ocp-bastion-listen.conf)/' /etc/httpd/conf/httpd.conf && \
    ! grep -Eq '^Listen 80\s*$' /etc/httpd/conf/httpd.conf

# Apply the bastion firewall service at image level so registry-based installs
# (bootc install / bootc switch) get the same rules as bib disk images.
RUN firewall-offline-cmd --zone=public --add-service=ocp-bastion

# Enable host-layer systemd units. Quadlets are generated at boot and are never
# enabled with systemctl enable during image build. podman.socket stays disabled.
RUN systemctl enable firewalld.service httpd.service ocp-bastion-firstboot.service

# Fail the build if the bootc image layout is invalid.
RUN bootc container lint
