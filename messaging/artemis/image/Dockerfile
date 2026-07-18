# Built from the upstream binary tarball because Docker Hub's official image
# (apache/activemq-artemis) stopped publishing at 2.44.0, and we want 2.55.0 to
# match the local learning install. Build on pi2 (native arm64, cri-dockerd
# shares the image store with K3s):
#   scp apache-artemis-2.55.0-bin.tar.gz Dockerfile docker-run.sh pi2:/tmp/artemis-build/
#   ssh pi2 "cd /tmp/artemis-build && sudo docker build -t sntb/artemis:2.55.0 ."
FROM eclipse-temurin:21-jre-noble

# ADD auto-extracts the tarball -> /opt/apache-artemis-2.55.0 (the "product" dir)
ADD apache-artemis-2.55.0-bin.tar.gz /opt/
RUN ln -s /opt/apache-artemis-2.55.0 /opt/artemis \
    && groupadd -g 1001 artemis \
    && useradd -u 1001 -g artemis -m -d /var/lib/artemis artemis

COPY --chmod=0755 docker-run.sh /docker-run.sh

# The broker "instance" (config, users, journal) is created here on first run
# and lives on the PVC in k8s.
ENV ARTEMIS_INSTANCE=/var/lib/artemis-instance
VOLUME /var/lib/artemis-instance

EXPOSE 61616 5672 1883 61613 8161
USER artemis
ENTRYPOINT ["/docker-run.sh"]
CMD ["run"]
