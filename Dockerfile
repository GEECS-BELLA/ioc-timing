ARG IMAGE_EXT

ARG REGISTRY=ghcr.io/epics-containers
# Built on the plain epics-base developer image (7.0.10ec2): the template's
# iocStats, pvlogging and autosave, plus asyn and delaygen from ibek-support
# pinned at 8545fa2 (the commit ioc-motion builds with). No vendor code.
ARG RUNTIME=${REGISTRY}/epics-base${IMAGE_EXT}-runtime:7.0.10ec2
ARG DEVELOPER=${REGISTRY}/epics-base${IMAGE_EXT}-developer:7.0.10ec2

##### build stage ##############################################################
FROM  ${DEVELOPER} AS developer

# The devcontainer mounts the project root to /epics/generic-source
# Using the same location here makes devcontainer/runtime differences transparent.
ENV SOURCE_FOLDER=/epics/generic-source
# connect ioc source folder to its know location
RUN ln -s ${SOURCE_FOLDER}/ioc ${IOC}

# get the current versions of pvi and ibek
COPY requirements.txt requirements.txt
RUN uv pip install --upgrade -r requirements.txt

WORKDIR ${SOURCE_FOLDER}/ibek-support

COPY ibek-support/_ansible _ansible
ENV PATH=$PATH:${SOURCE_FOLDER}/ibek-support/_ansible

COPY ibek-support/iocStats/ iocStats
RUN ansible.sh iocStats

COPY ibek-support/pvlogging/ pvlogging/
RUN ansible.sh pvlogging

COPY ibek-support/autosave/ autosave
RUN ansible.sh autosave

# linux-gpib's user library (libgpib, GPL-2.0-or-later; not a vendor SDK,
# decision 12) for asyn's drvLinuxGpib (the DG535 behind an NI GPIB-USB-HS,
# README "DG535"). The library and its headers; gpib_config is built with
# them but stays in this stage (the runtime copies libgpib only): the board
# is configured on the host, by geecs-epics' Ansible. No udev rules, no
# language bindings.
# The source is the release tarball, pinned by its SHA-256.
ARG LINUX_GPIB_VERSION=4.3.7
ARG LINUX_GPIB_SHA256=b3ff812606865c85b58b012a4218a6fe3b82d177c8c0abc795cb22db41f3ad68
RUN cd /tmp && curl -fsSL -o linux-gpib.tar.gz \
      "https://sourceforge.net/projects/linux-gpib/files/linux-gpib%20for%203.x.x%20and%202.6.x%20kernels/${LINUX_GPIB_VERSION}/linux-gpib-${LINUX_GPIB_VERSION}.tar.gz/download" \
    && echo "${LINUX_GPIB_SHA256}  linux-gpib.tar.gz" | sha256sum -c - \
    && tar xzf linux-gpib.tar.gz \
    && tar xzf linux-gpib-${LINUX_GPIB_VERSION}/linux-gpib-user-${LINUX_GPIB_VERSION}.tar.gz \
    && cd linux-gpib-user-${LINUX_GPIB_VERSION} \
    && ./configure --prefix=/usr/local --sysconfdir=/etc --disable-all-bindings \
         --disable-documentation --disable-html-docs --disable-manpages \
    && make -C include install && make -C lib && make -C lib install && ldconfig \
    && cd /tmp && rm -rf linux-gpib*

# asyn with LINUX_GPIB=YES: asyn's configure/CONFIG_SITE includes
# $(TOP)/../CONFIG_SITE.local after its own LINUX_GPIB=NO, so this file
# switches drvLinuxGpib on without a second copy of the upstream recipe (the
# ansible find step allows one per module). drvLinuxGpib.dbd joins the IOC's
# dbd list after asyn is built.
RUN echo "LINUX_GPIB = YES" > /epics/support/CONFIG_SITE.local
COPY ibek-support/asyn/ asyn
RUN ansible.sh asyn \
    && { grep -qx drvLinuxGpib.dbd /epics/support/configure/dbd_list \
         || echo drvLinuxGpib.dbd >> /epics/support/configure/dbd_list; }

# epics-modules/delaygen a2e58d7 (drvAsynDG645 for the SRS DG645) with the
# init-clear-status patch (README "DG645"). Upstream ibek-support has no
# recipe for it, so this copy is the only one and ansible finds the module once.
COPY ibek-support-geecs/delaygen/ ${SOURCE_FOLDER}/ibek-support-geecs/delaygen/
RUN ansible.sh delaygen

# get the ioc source and build it
COPY ioc ${SOURCE_FOLDER}/ioc
RUN ansible.sh ioc

# generate a manifest of installed EPICS modules and python packages
# IOC_VERSION is declared here, not earlier: every RUN after an ARG sees it,
# so a new value (each branch or tag) would rebuild all the steps above
ARG IOC_VERSION=unknown
COPY scripts/generate_manifest.py /tmp/generate_manifest.py
RUN python3 /tmp/generate_manifest.py "${IOC_VERSION}"

##### runtime preparation stage ################################################
FROM developer AS runtime_prep

# get the products from the build stage and reduce to runtime assets only
# /python is created by uv and is needed in the runtime target
# /epics/versions.json is the manifest of support module and python versions
RUN ibek ioc extract-runtime-assets /assets /python /epics/versions.json

##### runtime stage ############################################################
FROM ${RUNTIME} AS runtime

# get runtime assets from the preparation stage
COPY --from=runtime_prep /assets /

# install runtime system dependencies, collected from install.sh scripts
RUN ibek support apt-install-runtime-packages

# libgpib (see the build stage) beside the IOC, which links it through asyn
COPY --from=runtime_prep /usr/local/lib/libgpib.so.0* /usr/local/lib/
RUN ldconfig

# launch the startup script with stdio-expose to allow console connections
CMD ["bash", "-c", "${IOC}/start.sh"]
