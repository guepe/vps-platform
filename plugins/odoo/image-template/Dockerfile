# Recipe for the Odoo image, kept in apps/odoo/image/ and in the backup.
# Edit it (and addons-requirements.txt), then run: vps-platform plugin install odoo
# The platform builds the image when it is missing or when this folder changed, and a
# recovery on a new server builds the same image again from the restored folder.
# For a repeatable build pin the base image by digest and the Python packages by
# version: vps-platform plugin run odoo image-pins
FROM odoo:19.0
USER root
COPY addons-requirements.txt /tmp/addons-requirements.txt
RUN pip3 install --break-system-packages --no-cache-dir --ignore-installed \
        typing_extensions idna \
    && pip3 install --break-system-packages --no-cache-dir -r /tmp/addons-requirements.txt
USER odoo
