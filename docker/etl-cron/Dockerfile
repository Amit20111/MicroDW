# Scheduler for the MicroDW ETL: the postgres:16 image already has psql,
# bash and flock; we only add cron. Runs backend/etl/run_etl.sh nightly.
FROM postgres:16
RUN apt-get update \
 && apt-get install -y --no-install-recommends cron \
 && rm -rf /var/lib/apt/lists/*
COPY crontab /etc/cron.d/microdw-etl
COPY entrypoint.sh /usr/local/bin/microdw-cron-entrypoint.sh
RUN chmod 0644 /etc/cron.d/microdw-etl && mkdir -p /var/log/microdw
ENTRYPOINT ["bash", "/usr/local/bin/microdw-cron-entrypoint.sh"]
