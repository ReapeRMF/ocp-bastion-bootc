# syntax=docker/dockerfile:1
#
# Image Mode (bootc) Air-Gapped OpenShift Bastion
#
# Default base image uses CentOS Stream 9 bootc for zero-entitlement builds and CI.
# To build on Red Hat Enterprise Linux 9 Image Mode, override BASE_IMAGE:
#   podman build --build-arg BASE_IMAGE=registry.redhat.io/rhel9/rhel-bootc:9.5 -t ocp-bastion-bootc:latest .
#
# Security: ZERO secrets, vault passwords, pull secrets, or site-specific IPs are
# baked into this image. Runtime credentials live in /etc/ocp-bastion/*.env (0600)
# populated at first boot or via deployment automation.

ARG BASE_IMAGE=quay.io/centos-bootc/centos-bootc:stream9
FROM ${BASE_IMAGE}

LABEL org.opencontainers.image.title="ocp-bastion-bootc" \
      org.opencontainers.image.description="Immutable Image Mode (bootc) bastion for air-gapped OpenShift bare-metal deployments" \
      org.opencontainers.image.licenses="MIT-0" \
      io.openshift.airgap.architecture="unified-postgres-quadlets"

# Install minimal host-layer packages required for container runtime,
# firewalling, TLS reverse-proxy termination, PXE/TFTP support, and air-gap tooling.
RUN dnf -y install \
        dnsmasq \
        firewalld \
        httpd \
        jq \
        mod_ssl \
        podman \
        python3 \
        rsync \
        skopeo \
        tftp-server && \
    dnf -y clean all && \
    rm -rf /var/cache/dnf /var/log/dnf*.log

# Install declarative system users (sysusers.d) and mutable /var directory layout (tmpfiles.d).
# In Image Mode (bootc), /var is persistent host state across atomic upgrades, so
# runtime directories under /var must be declared in tmpfiles.d rather than only mkdir'd at build time.
COPY rootfs/usr/lib/sysusers.d/ocp-bastion.conf /usr/lib/sysusers.d/ocp-bastion.conf
COPY rootfs/usr/lib/tmpfiles.d/ocp-bastion.conf /usr/lib/tmpfiles.d/ocp-bastion.conf

# Install declarative Podman Quadlet units (.network, .volume, .container).
# podman-system-generator converts these into systemd units automatically at boot.
COPY rootfs/etc/containers/systemd/ /etc/containers/systemd/

# Install firewalld service definition, example dnsmasq config, and first-boot helpers.
COPY rootfs/etc/firewalld/services/ocp-bastion.xml /etc/firewalld/services/ocp-bastion.xml
COPY rootfs/etc/ocp-bastion/dnsmasq/pxe.conf.example /etc/ocp-bastion/dnsmasq/pxe.conf.example
COPY rootfs/usr/local/share/ocp-bastion/ /usr/local/share/ocp-bastion/
COPY rootfs/usr/local/share/ocp-bastion/httpd/ocp-bastion-ui.conf /etc/httpd/conf.d/ocp-bastion-ui.conf

RUN chmod 0755 /usr/local/share/ocp-bastion/scripts/init-firstboot-env.sh && \
    chmod 0644 /etc/containers/systemd/*.container \
               /etc/containers/systemd/*.network \
               /etc/containers/systemd/*.volume && \
    mkdir -p /etc/ocp-bastion/certs /etc/ocp-bastion/tokens /etc/ocp-bastion/dnsmasq && \
    chmod 0750 /etc/ocp-bastion /etc/ocp-bastion/certs /etc/ocp-bastion/tokens

# Enable host-layer systemd units.
# Note: Quadlets in /etc/containers/systemd/ are generated dynamically at boot and
# must NOT be enabled with systemctl enable during image build.
RUN systemctl enable firewalld.service httpd.service podman.socket

# Validate bootc image layout when bootc CLI is present in the base image.
RUN if command -v bootc >/dev/null 2>&1; then bootc container lint; fi
