-- =====================================================================
-- Carsharing-Datenbank: Aufbau des Schemas
-- Datenbanken HS 2026, Gruppe Schmid / Jäckle / Greitmann
--
-- Umsetzung des Relationenschemas aus P3. Das Skript kann beliebig oft
-- ausgeführt werden, es löscht das Schema jeweils komplett und baut es
-- neu auf.
--
-- Reihenfolge: 01_schema -> 02_test_data -> 03_queries -> 04_validation
-- Aufruf: psql -v ON_ERROR_STOP=1 -d <datenbank> -f sql/01_schema.sql
-- =====================================================================

SET client_min_messages = warning;
SET client_encoding = 'UTF8';
SET TIME ZONE 'Europe/Zurich';

-- btree_gist wird für den EXCLUDE-Constraint auf booking benötigt
-- (Gleichheit auf vehicle_id zusammen mit Überlappung von Zeitbereichen)
CREATE EXTENSION IF NOT EXISTS btree_gist;

DROP SCHEMA IF EXISTS carsharing CASCADE;
CREATE SCHEMA carsharing;
SET search_path TO carsharing, public;


-- ---------------------------------------------------------------------
-- Stammdaten
-- ---------------------------------------------------------------------

CREATE TABLE category (
    category_id  BIGINT GENERATED ALWAYS AS IDENTITY,
    name         VARCHAR(50)  NOT NULL,
    hourly_rate  NUMERIC(6,2) NOT NULL,
    km_rate      NUMERIC(6,2) NOT NULL,
    CONSTRAINT pk_category PRIMARY KEY (category_id),
    CONSTRAINT uq_category_name UNIQUE (name),
    CONSTRAINT chk_category_hourly_rate CHECK (hourly_rate > 0),
    CONSTRAINT chk_category_km_rate CHECK (km_rate > 0)
);

CREATE TABLE feature (
    feature_id  BIGINT GENERATED ALWAYS AS IDENTITY,
    name        VARCHAR(50) NOT NULL,
    CONSTRAINT pk_feature PRIMARY KEY (feature_id),
    CONSTRAINT uq_feature_name UNIQUE (name)
);

CREATE TABLE station (
    station_id  BIGINT GENERATED ALWAYS AS IDENTITY,
    name        VARCHAR(100) NOT NULL,
    street      VARCHAR(100) NOT NULL,
    zip         CHAR(4)      NOT NULL,
    city        VARCHAR(100) NOT NULL,
    capacity    INTEGER      NOT NULL,
    CONSTRAINT pk_station PRIMARY KEY (station_id),
    CONSTRAINT uq_station_name UNIQUE (name),
    CONSTRAINT chk_station_zip CHECK (zip ~ '^[0-9]{4}$'),
    CONSTRAINT chk_station_capacity CHECK (capacity > 0)
);

CREATE TABLE vehicle (
    vehicle_id       BIGINT GENERATED ALWAYS AS IDENTITY,
    plate            VARCHAR(12),
    status           VARCHAR(20) NOT NULL DEFAULT 'available',
    current_km       INTEGER     NOT NULL,
    next_service_km  INTEGER     NOT NULL,
    station_id       BIGINT      NOT NULL,
    category_id      BIGINT      NOT NULL,
    CONSTRAINT pk_vehicle PRIMARY KEY (vehicle_id),
    -- UNIQUE erlaubt mehrere NULL, mehrere ausgemusterte Fahrzeuge sind also möglich
    CONSTRAINT uq_vehicle_plate UNIQUE (plate),
    CONSTRAINT chk_vehicle_status CHECK (status IN ('available', 'out_of_service', 'retired')),
    -- ausgemustert genau dann, wenn kein Kennzeichen
    CONSTRAINT chk_vehicle_plate_retired CHECK ((status = 'retired') = (plate IS NULL)),
    CONSTRAINT chk_vehicle_current_km CHECK (current_km >= 0),
    CONSTRAINT chk_vehicle_next_service_km CHECK (next_service_km >= 0),
    CONSTRAINT fk_vehicle_station FOREIGN KEY (station_id)
        REFERENCES station (station_id) ON DELETE RESTRICT ON UPDATE NO ACTION,
    CONSTRAINT fk_vehicle_category FOREIGN KEY (category_id)
        REFERENCES category (category_id) ON DELETE RESTRICT ON UPDATE NO ACTION
);

CREATE TABLE member (
    member_id            BIGINT GENERATED ALWAYS AS IDENTITY,
    email                VARCHAR(254) NOT NULL,
    first_name           VARCHAR(50)  NOT NULL,
    last_name            VARCHAR(50)  NOT NULL,
    licence_valid_until  DATE         NOT NULL,
    is_blocked           BOOLEAN      NOT NULL DEFAULT false,
    CONSTRAINT pk_member PRIMARY KEY (member_id),
    CONSTRAINT uq_member_email UNIQUE (email),
    -- nur Kleinschreibung, damit UNIQUE auch Anna@... und anna@... als gleich erkennt
    CONSTRAINT chk_member_email_lower CHECK (email = lower(email))
);


-- ---------------------------------------------------------------------
-- Buchungen und Fahrten
-- ---------------------------------------------------------------------

CREATE TABLE booking (
    booking_id  BIGINT GENERATED ALWAYS AS IDENTITY,
    start_time  TIMESTAMPTZ NOT NULL,
    end_time    TIMESTAMPTZ NOT NULL,
    status      VARCHAR(20) NOT NULL DEFAULT 'confirmed',
    member_id   BIGINT      NOT NULL,
    vehicle_id  BIGINT      NOT NULL,
    CONSTRAINT pk_booking PRIMARY KEY (booking_id),
    CONSTRAINT chk_booking_time CHECK (end_time > start_time),
    CONSTRAINT chk_booking_status CHECK (status IN ('confirmed', 'cancelled', 'completed')),
    CONSTRAINT fk_booking_member FOREIGN KEY (member_id)
        REFERENCES member (member_id) ON DELETE RESTRICT ON UPDATE NO ACTION,
    CONSTRAINT fk_booking_vehicle FOREIGN KEY (vehicle_id)
        REFERENCES vehicle (vehicle_id) ON DELETE RESTRICT ON UPDATE NO ACTION,
    -- keine zwei nicht stornierten Buchungen desselben Fahrzeugs mit
    -- überlappendem Zeitraum (wie P3: bestätigte und abgeschlossene, P2
    -- nennt nur bestätigte); tstzrange ist standardmässig [start, end),
    -- 10-14 Uhr und 14-16 Uhr gelten daher nicht als Überschneidung
    CONSTRAINT excl_booking_overlap EXCLUDE USING gist (
        vehicle_id WITH =,
        tstzrange(start_time, end_time) WITH &&
    ) WHERE (status <> 'cancelled')
);

-- schwache Entität: PK = booking_id, wird erst nach der Rückgabe angelegt
CREATE TABLE trip (
    booking_id    BIGINT       NOT NULL,
    actual_start  TIMESTAMPTZ  NOT NULL,
    actual_end    TIMESTAMPTZ  NOT NULL,
    km_start      INTEGER      NOT NULL,
    km_end        INTEGER      NOT NULL,
    cost          NUMERIC(8,2) NOT NULL,
    CONSTRAINT pk_trip PRIMARY KEY (booking_id),
    CONSTRAINT chk_trip_time CHECK (actual_end > actual_start),
    CONSTRAINT chk_trip_km_start CHECK (km_start >= 0),
    CONSTRAINT chk_trip_km CHECK (km_end >= km_start),
    CONSTRAINT chk_trip_cost CHECK (cost >= 0),
    CONSTRAINT fk_trip_booking FOREIGN KEY (booking_id)
        REFERENCES booking (booking_id) ON DELETE RESTRICT ON UPDATE NO ACTION
);


-- ---------------------------------------------------------------------
-- Schäden und Umbuchungen
-- ---------------------------------------------------------------------

CREATE TABLE damage_report (
    report_id    BIGINT GENERATED ALWAYS AS IDENTITY,
    reported_at  TIMESTAMPTZ NOT NULL,
    severity     VARCHAR(10) NOT NULL,
    description  TEXT        NOT NULL,
    vehicle_id   BIGINT      NOT NULL,
    member_id    BIGINT      NOT NULL,
    CONSTRAINT pk_damage_report PRIMARY KEY (report_id),
    CONSTRAINT chk_damage_report_severity CHECK (severity IN ('minor', 'moderate', 'severe')),
    CONSTRAINT fk_damage_report_vehicle FOREIGN KEY (vehicle_id)
        REFERENCES vehicle (vehicle_id) ON DELETE RESTRICT ON UPDATE NO ACTION,
    CONSTRAINT fk_damage_report_member FOREIGN KEY (member_id)
        REFERENCES member (member_id) ON DELETE RESTRICT ON UPDATE NO ACTION
);

-- das alte Fahrzeug steht nicht hier, sondern ergibt sich über
-- report_id aus damage_report.vehicle_id (siehe Design Log P3)
CREATE TABLE reassignment (
    reassignment_id  BIGINT GENERATED ALWAYS AS IDENTITY,
    reassigned_at    TIMESTAMPTZ NOT NULL,
    member_notified  BOOLEAN     NOT NULL DEFAULT false,
    report_id        BIGINT      NOT NULL,
    booking_id       BIGINT      NOT NULL,
    new_vehicle_id   BIGINT,     -- NULL bedeutet: Buchung wurde storniert
    CONSTRAINT pk_reassignment PRIMARY KEY (reassignment_id),
    CONSTRAINT uq_reassignment_report_booking UNIQUE (report_id, booking_id),
    CONSTRAINT fk_reassignment_report FOREIGN KEY (report_id)
        REFERENCES damage_report (report_id) ON DELETE RESTRICT ON UPDATE NO ACTION,
    CONSTRAINT fk_reassignment_booking FOREIGN KEY (booking_id)
        REFERENCES booking (booking_id) ON DELETE RESTRICT ON UPDATE NO ACTION,
    CONSTRAINT fk_reassignment_new_vehicle FOREIGN KEY (new_vehicle_id)
        REFERENCES vehicle (vehicle_id) ON DELETE RESTRICT ON UPDATE NO ACTION
);


-- ---------------------------------------------------------------------
-- M:N-Beziehungen equippedWith und requests
-- ---------------------------------------------------------------------

CREATE TABLE vehicle_feature (
    vehicle_id  BIGINT NOT NULL,
    feature_id  BIGINT NOT NULL,
    CONSTRAINT pk_vehicle_feature PRIMARY KEY (vehicle_id, feature_id),
    CONSTRAINT fk_vehicle_feature_vehicle FOREIGN KEY (vehicle_id)
        REFERENCES vehicle (vehicle_id) ON DELETE CASCADE ON UPDATE NO ACTION,
    CONSTRAINT fk_vehicle_feature_feature FOREIGN KEY (feature_id)
        REFERENCES feature (feature_id) ON DELETE RESTRICT ON UPDATE NO ACTION
);

CREATE TABLE booking_feature (
    booking_id  BIGINT NOT NULL,
    feature_id  BIGINT NOT NULL,
    CONSTRAINT pk_booking_feature PRIMARY KEY (booking_id, feature_id),
    CONSTRAINT fk_booking_feature_booking FOREIGN KEY (booking_id)
        REFERENCES booking (booking_id) ON DELETE CASCADE ON UPDATE NO ACTION,
    CONSTRAINT fk_booking_feature_feature FOREIGN KEY (feature_id)
        REFERENCES feature (feature_id) ON DELETE RESTRICT ON UPDATE NO ACTION
);


-- ---------------------------------------------------------------------
-- Trigger für Regeln, die sich nicht als CHECK formulieren lassen
-- (alle Regeln stammen aus P1/P2, siehe auch Design Log P3)
-- ---------------------------------------------------------------------

-- Regel 1: Nur nicht gesperrte Member mit gültigem Führerausweis dürfen
-- buchen. Der Ausweis muss am Tag des Buchungsbeginns noch gültig sein.
-- Der Tag wird in Schweizer Zeit bestimmt, damit das Ergebnis nicht von
-- der Zeitzone der Sitzung abhängt.
-- Geprüft wird nur bei bestätigten Buchungen, damit alte Buchungen
-- abgeschlossen werden können, auch wenn der Member inzwischen gesperrt ist.
CREATE FUNCTION check_booking_member() RETURNS trigger
LANGUAGE plpgsql AS $$
DECLARE
    m member%ROWTYPE;
BEGIN
    SELECT * INTO m FROM member WHERE member_id = NEW.member_id;
    IF NOT FOUND THEN
        RETURN NEW;  -- fehlenden Member meldet der Fremdschlüssel
    END IF;
    IF m.is_blocked THEN
        RAISE EXCEPTION 'Member % ist gesperrt und darf nicht buchen', NEW.member_id;
    END IF;
    IF m.licence_valid_until < (NEW.start_time AT TIME ZONE 'Europe/Zurich')::date THEN
        RAISE EXCEPTION 'Führerausweis von Member % ist am % nicht mehr gültig (gültig bis %)',
            NEW.member_id, (NEW.start_time AT TIME ZONE 'Europe/Zurich')::date, m.licence_valid_until;
    END IF;
    RETURN NEW;
END;
$$;

CREATE TRIGGER trg_booking_member
    BEFORE INSERT OR UPDATE OF member_id, start_time, status ON booking
    FOR EACH ROW
    WHEN (NEW.status = 'confirmed')
    EXECUTE FUNCTION check_booking_member();


-- Regel 2: Das Fahrzeug einer bestätigten Buchung besitzt alle Merkmale,
-- die in booking_feature angefordert werden. Die Regel betrifft drei
-- Tabellen (booking, booking_feature, vehicle_feature) und wird deshalb
-- an allen drei geprüft. Weil eine Buchung zuerst angelegt wird und die
-- Merkmale erst danach dazukommen, laufen die Prüfungen als
-- Constraint-Trigger erst beim COMMIT (DEFERRABLE INITIALLY DEFERRED).
CREATE FUNCTION check_booking_features() RETURNS trigger
LANGUAGE plpgsql AS $$
DECLARE
    missing TEXT;
BEGIN
    SELECT string_agg(f.name, ', ' ORDER BY f.name) INTO missing
    FROM booking b
    JOIN booking_feature bf ON bf.booking_id = b.booking_id
    JOIN feature f ON f.feature_id = bf.feature_id
    WHERE b.booking_id = NEW.booking_id
      AND b.status = 'confirmed'
      AND NOT EXISTS (
          SELECT 1
          FROM vehicle_feature vf
          WHERE vf.vehicle_id = b.vehicle_id
            AND vf.feature_id = bf.feature_id
      );

    IF missing IS NOT NULL THEN
        RAISE EXCEPTION 'Fahrzeug von Buchung % hat nicht alle angeforderten Merkmale (fehlt: %)',
            NEW.booking_id, missing;
    END IF;
    RETURN NULL;
END;
$$;

-- neues angefordertes Merkmal
CREATE CONSTRAINT TRIGGER trg_booking_feature_check
    AFTER INSERT OR UPDATE ON booking_feature
    DEFERRABLE INITIALLY DEFERRED
    FOR EACH ROW
    EXECUTE FUNCTION check_booking_features();

-- anderes Fahrzeug (z. B. Umbuchung) oder Buchung wieder bestätigt
CREATE CONSTRAINT TRIGGER trg_booking_vehicle_check
    AFTER INSERT OR UPDATE OF vehicle_id, status ON booking
    DEFERRABLE INITIALLY DEFERRED
    FOR EACH ROW
    EXECUTE FUNCTION check_booking_features();


-- Merkmal wird einem Fahrzeug weggenommen: alle bestätigten Buchungen
-- dieses Fahrzeugs müssen ihre angeforderten Merkmale weiterhin haben
CREATE FUNCTION check_vehicle_feature_removal() RETURNS trigger
LANGUAGE plpgsql AS $$
DECLARE
    affected TEXT;
BEGIN
    SELECT string_agg(DISTINCT b.booking_id::text, ', ') INTO affected
    FROM booking b
    JOIN booking_feature bf ON bf.booking_id = b.booking_id
    WHERE b.vehicle_id = OLD.vehicle_id
      AND b.status = 'confirmed'
      AND NOT EXISTS (
          SELECT 1
          FROM vehicle_feature vf
          WHERE vf.vehicle_id = b.vehicle_id
            AND vf.feature_id = bf.feature_id
      );

    IF affected IS NOT NULL THEN
        RAISE EXCEPTION 'Merkmal wird von bestätigten Buchungen für Fahrzeug % benötigt (Buchungen: %)',
            OLD.vehicle_id, affected;
    END IF;
    RETURN NULL;
END;
$$;

CREATE CONSTRAINT TRIGGER trg_vehicle_feature_check
    AFTER UPDATE OR DELETE ON vehicle_feature
    DEFERRABLE INITIALLY DEFERRED
    FOR EACH ROW
    EXECUTE FUNCTION check_vehicle_feature_removal();


-- Regel 3: Umbuchungen werden nur durch schwere Schäden ausgelöst und
-- betreffen nur bestätigte Buchungen des beschädigten Fahrzeugs, die nach
-- der Meldung beginnen (P2, Annahme "Austausch bei schweren Schäden").
-- Das Ersatzfahrzeug ist ein anderes, verfügbares Fahrzeug derselben
-- Kategorie und Heimstation. NULL als new_vehicle_id bedeutet Stornierung.
-- Geprüft wird nur beim Anlegen, ändern lässt sich eine Umbuchung danach
-- nicht mehr (siehe Regel 4).
CREATE FUNCTION check_reassignment() RETURNS trigger
LANGUAGE plpgsql AS $$
DECLARE
    d      damage_report%ROWTYPE;
    b      booking%ROWTYPE;
    old_v  vehicle%ROWTYPE;
    new_v  vehicle%ROWTYPE;
BEGIN
    SELECT * INTO d FROM damage_report WHERE report_id = NEW.report_id;
    SELECT * INTO b FROM booking WHERE booking_id = NEW.booking_id;
    IF d.report_id IS NULL OR b.booking_id IS NULL THEN
        RETURN NEW;  -- meldet der Fremdschlüssel
    END IF;

    IF d.severity <> 'severe' THEN
        RAISE EXCEPTION 'Meldung % ist kein schwerer Schaden, keine Umbuchung möglich', NEW.report_id;
    END IF;
    IF b.status <> 'confirmed' THEN
        RAISE EXCEPTION 'Buchung % ist nicht bestätigt (Status %), keine Umbuchung möglich',
            NEW.booking_id, b.status;
    END IF;
    IF b.start_time <= d.reported_at THEN
        RAISE EXCEPTION 'Buchung % beginnt nicht nach der Meldung %', NEW.booking_id, NEW.report_id;
    END IF;
    IF NEW.reassigned_at < d.reported_at THEN
        RAISE EXCEPTION 'Umbuchung liegt zeitlich vor der Meldung %', NEW.report_id;
    END IF;
    -- die Buchung zeigt beim Anlegen noch auf das beschädigte Fahrzeug,
    -- danach wird booking.vehicle_id auf das Ersatzfahrzeug gesetzt
    IF b.vehicle_id <> d.vehicle_id THEN
        RAISE EXCEPTION 'Buchung % gehört nicht zum beschädigten Fahrzeug %',
            NEW.booking_id, d.vehicle_id;
    END IF;

    IF NEW.new_vehicle_id IS NOT NULL THEN
        SELECT * INTO old_v FROM vehicle WHERE vehicle_id = d.vehicle_id;
        SELECT * INTO new_v FROM vehicle WHERE vehicle_id = NEW.new_vehicle_id;

        IF new_v.vehicle_id = old_v.vehicle_id THEN
            RAISE EXCEPTION 'Ersatzfahrzeug muss ein anderes Fahrzeug sein';
        END IF;
        IF new_v.category_id <> old_v.category_id THEN
            RAISE EXCEPTION 'Ersatzfahrzeug % hat eine andere Kategorie als Fahrzeug %',
                new_v.vehicle_id, old_v.vehicle_id;
        END IF;
        IF new_v.station_id <> old_v.station_id THEN
            RAISE EXCEPTION 'Ersatzfahrzeug % steht an einer anderen Station als Fahrzeug %',
                new_v.vehicle_id, old_v.vehicle_id;
        END IF;
        IF new_v.status <> 'available' THEN
            RAISE EXCEPTION 'Ersatzfahrzeug % ist nicht verfügbar (Status %)',
                new_v.vehicle_id, new_v.status;
        END IF;
    END IF;

    RETURN NEW;
END;
$$;

CREATE TRIGGER trg_reassignment_check
    BEFORE INSERT ON reassignment
    FOR EACH ROW
    EXECUTE FUNCTION check_reassignment();


-- Regel 4: Schadensmeldungen und Umbuchungen werden nie gelöscht oder
-- überschrieben (P2, Nachvollziehbarkeit). Einzige Ausnahme: bei einer
-- Umbuchung darf member_notified von false auf true gesetzt werden,
-- sobald der Member informiert wurde.
-- TRUNCATE und DROP durch den Administrator sind damit nicht abgedeckt.
CREATE FUNCTION protect_history() RETURNS trigger
LANGUAGE plpgsql AS $$
BEGIN
    -- getrennte IFs, weil damage_report keine Spalte member_notified hat
    IF TG_TABLE_NAME = 'reassignment' AND TG_OP = 'UPDATE' THEN
        IF NOT OLD.member_notified AND NEW.member_notified
           AND NEW.reassignment_id = OLD.reassignment_id
           AND NEW.reassigned_at   = OLD.reassigned_at
           AND NEW.report_id       = OLD.report_id
           AND NEW.booking_id      = OLD.booking_id
           AND NEW.new_vehicle_id IS NOT DISTINCT FROM OLD.new_vehicle_id THEN
            RETURN NEW;
        END IF;
    END IF;

    RAISE EXCEPTION '% auf % ist nicht erlaubt, Einträge bleiben zur Nachvollziehbarkeit unverändert',
        TG_OP, TG_TABLE_NAME;
END;
$$;

CREATE TRIGGER trg_damage_report_protect
    BEFORE UPDATE OR DELETE ON damage_report
    FOR EACH ROW
    EXECUTE FUNCTION protect_history();

CREATE TRIGGER trg_reassignment_protect
    BEFORE UPDATE OR DELETE ON reassignment
    FOR EACH ROW
    EXECUTE FUNCTION protect_history();
