ARG GO_VERSION=1.27.3
FROM golang:${GO_VERSION}-alpine AS build

# Update libraries
RUN apk update && apk upgrade

# Set workdir
WORKDIR /go/src

# Build go package
COPY . /go/src/clamav-rest/
RUN cd /go/src/clamav-rest && go mod tidy && go build -v

FROM alpine:3.25

# Copy compiled clamav-rest binary from build container to production container
COPY --from=build /go/src/clamav-rest/clamav-rest /usr/bin/

# Update & Install tzdata
RUN apk update && apk upgrade && apk add --no-cache tzdata

# Enable Bash & logrotate
RUN apk add bash logrotate

COPY clamavlogrotate /etc/logrotate.d/clamav

# Set timezone to Europe/Zurich
ENV TZ=Europe/Zurich

# Create SSL directory for runtime-mounted certificates
RUN mkdir -p /etc/ssl/clamav-rest

# Install ClamAV
RUN apk --no-cache add clamav clamav-libunrar \
  && mkdir /run/clamav \
  && chown clamav:clamav /run/clamav 


# Remove distrusted root CAs (emSign, AAA Certificate Services) from the system CA bundle.
# Keep this after the last apk call: a later upgrade of ca-certificates-bundle restores them.
# The script fails the build if one of them is still in /etc/ssl/certs afterwards.
COPY remove-distrusted-roots.sh /tmp/
RUN apk add --no-cache --virtual .ca-filter openssl \
  && /tmp/remove-distrusted-roots.sh \
  && apk del --no-cache .ca-filter \
  && rm /tmp/remove-distrusted-roots.sh

# Configure clamAV to run in foreground with port 3310
RUN sed -i 's/^#Foreground .*$/Foreground yes/g' /etc/clamav/clamd.conf \
  && sed -i 's/^#TCPSocket .*$/TCPSocket 3310/g' /etc/clamav/clamd.conf \
  && sed -i 's/^#Foreground .*$/Foreground yes/g' /etc/clamav/freshclam.conf

RUN freshclam --quiet --no-dns

COPY entrypoint.sh seed-database.sh /usr/bin/

RUN mkdir -p /clamav/etc \
  && mkdir -p /clamav/data \
  && mkdir -p /clamav/tmp 

RUN chown -R clamav:clamav /clamav \
  && chown -R clamav:clamav /var/log/clamav \
  && chown -R clamav:clamav /run/clamav 


ENV PORT=9000
ENV SSL_PORT=9443
ENV MAX_SCAN_SIZE=100M
ENV MAX_FILE_SIZE=25M
ENV MAX_RECURSION=16
ENV MAX_FILES=10000
ENV MAX_EMBEDDEDPE=10M
ENV MAX_HTMLNORMALIZE=10M
ENV MAX_HTMLNOTAGS=2M
ENV MAX_SCRIPTNORMALIZE=5M
ENV MAX_ZIPTYPERCG=1M
ENV MAX_PARTITIONS=50
ENV MAX_ICONSPE=100
ENV MAX_RECONNECT_TIME=30
ENV PCRE_MATCHLIMIT=100000
ENV PCRE_RECMATCHLIMIT=2000
ENV SIGNATURE_CHECKS=2
ENV ALLOW_ORIGINS=*

USER clamav

ENTRYPOINT [ "entrypoint.sh" ]
