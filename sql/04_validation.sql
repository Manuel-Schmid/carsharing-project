-- =====================================================================
-- Carsharing-Datenbank: Validierung und erwartete Fehlerfälle
--
-- Voraussetzung: 01_schema.sql, 02_test_data.sql und 03_queries.sql
-- wurden in dieser Reihenfolge ausgeführt (einige Tests prüfen den
-- Zustand nach den Änderungen Q4 bis Q6, V62 braucht die View
-- reassignment_log aus Q13).
--
-- Jeder Test schreibt eine Zeile in die temporäre Tabelle testlauf.
-- Datenänderungen in Tests werden immer zurückgesetzt, die Testdaten
-- bleiben also unverändert und das Skript kann wiederholt werden.
-- Am Schluss steht die Übersicht aller Tests.
--
-- Teil A  Schlüssel, UNIQUE, CHECK, Fremdschlüssel       V01 - V21
-- Teil B  Trigger                                        V22 - V45
-- Teil C  Abfragen: Grenzfälle und falsche Formulierungen V46 - V67
-- Teil D  bewusste Grenzen des Schemas                   G1  - G7
-- =====================================================================

SET client_encoding = 'UTF8';
SET TIME ZONE 'Europe/Zurich';
SET search_path TO carsharing, public;
SET client_min_messages = warning;


-- ---------------------------------------------------------------------
-- Behauptungen zu den wichtigsten Queries aus 03_queries.sql
-- (Tatsächlich = Ergebnis unseres Laufs, Details im jeweiligen Test)
--
-- | Query | Behauptung                                       | Testdaten                                                      | Erwartet                                       | Tatsächlich             | Schluss            |
-- |-------|--------------------------------------------------|----------------------------------------------------------------|------------------------------------------------|-------------------------|--------------------|
-- | Q1    | nur Fahrzeuge in Betrieb, retired fehlt          | Wattwil: 20-23 verfügbar, 24 retired                           | 20, 21, 22, 23                                 | gleich (V64)            | korrekt            |
-- | Q2    | alle Buchungen eines Members, offene ohne Kosten | Anna: 3 abgeschlossene, 1 künftige Buchung                     | 103, 129, 118, 101 (offen)                     | gleich (V65)            | korrekt            |
-- | Q3    | nur freie Fahrzeuge mit allen Merkmalen          | St. Gallen, Kombi, 05.12. 16-18 Uhr, Kindersitz + Winterreifen | nur 13 (12 ausser Betrieb, 14 ohne Kindersitz) | 13                      | korrekt            |
-- | Q3    | leeres Ergebnis, wenn alles belegt ist           | gleiche Suche 11-15 Uhr (V46)                                  | kein Fahrzeug                                  | kein Fahrzeug           | korrekt            |
-- | Q3    | angrenzende Buchung ist keine Überschneidung     | Buchung 102 endet 16:00, Suche ab 16:00                        | 13 wird gefunden                               | 13                      | korrekt            |
-- | Q3    | mehrere Treffer                                  | Wattwil, Kombi, Kindersitz, 08.12. (V49)                       | 21, 22                                         | 21, 22                  | korrekt            |
-- | Q4    | Buchung und Merkmale werden zusammen angelegt    | Daniel, Fahrzeug 13, 05.12. 16-18 Uhr                          | Buchung 139, danach Q3 leer                    | 139, Q3 leer (V47, V58) | korrekt            |
-- | Q6    | Trip, km-Stand und Status werden nachgeführt     | Buchung 124, Rückgabe 12:10 mit 9046 km                        | 55.67 / 9046 / completed                       | gleich (V59)            | korrekt            |
-- | Q7    | Stunden zählen im Startmonat, ohne Stornos       | Fahrzeug 14, Buchung 115 über die Monatsgrenze                 | Sep 12 h, Okt 14 h, Nov keine Zeile            | 12 / 14 / keine         | korrekt, Grenze G4 |
-- | Q8    | richtige Gruppen und Summen                      | St. Gallen / Kombi: Fahrten 109, 110, 112, 114, 115            | 8 Gruppen, 5 Fahrten, 1042.30                  | gleich (V60)            | korrekt            |
-- | Q9    | Kategorie ohne Fahrten bleibt mit 0 erhalten     | Elektro-Kleinwagen ohne Fahrzeuge                              | 4 Zeilen                                       | 4 Zeilen (V55)          | korrekt            |
-- | Q10   | Grenze 1000 km inklusive, retired ausgenommen    | Fahrzeug 23 genau 1000 km, 24 retired                          | 13, 32, 10, 15, 21, 23                         | gleich (V61)            | korrekt            |
-- | Q11   | keine Vervielfachung durch den Join              | Kombi: 6 Fahrzeuge mit Fahrten, 5 Meldungen                    | 2051 km, 3 schwere                             | gleich (V53)            | korrekt            |
-- | Q12   | Top 3 je Kategorie, weniger wenn es weniger gibt | Transporter hat nur 2 Fahrzeuge                                | 10,11,20 / 14,22,21 / 15,23                    | gleich (V66)            | korrekt            |
-- | Q13a  | nur nicht benachrichtigte Member                 | 4 Umbuchungen, eine mit member_notified false                  | genau Buchung 111                              | 111 (V62)               | korrekt            |
-- | Q14a  | Anti-Join findet Member ohne Buchung             | Jonas hat nie gebucht                                          | Member 10                                      | 10 (V63)                | korrekt            |
-- | Q14b  | EXCEPT findet Fahrzeuge ohne Novemberfahrt       | Fahrt 115 beginnt am 31.10.                                    | 14, 21, 32                                     | gleich (V67)            | korrekt            |
-- ---------------------------------------------------------------------


-- ---------------------------------------------------------------------
-- Hilfsmittel für die Tests (nur temporär, nicht Teil des Schemas)
-- ---------------------------------------------------------------------
DROP TABLE IF EXISTS pg_temp.testlauf;
CREATE TEMP TABLE testlauf (
    lauf_nr       SERIAL,
    nr            TEXT,
    fall          TEXT,
    erwartet      TEXT,
    tatsaechlich  TEXT,
    bestanden     BOOLEAN
);

-- Führt p_sql aus und erwartet einen Fehler mit dem SQLSTATE p_state.
-- Wichtige SQLSTATEs: 23505 unique_violation, 23514 check_violation,
-- 23P01 exclusion_violation, 23503 foreign_key_violation,
-- P0001 Fehler aus unseren Triggern (RAISE EXCEPTION).
-- Läuft p_sql ohne Fehler durch, wird mit ZZ999 abgebrochen, damit auch
-- dann nichts gespeichert bleibt.
CREATE FUNCTION pg_temp.erwarte_fehler(p_nr TEXT, p_fall TEXT, p_sql TEXT, p_state TEXT)
RETURNS void LANGUAGE plpgsql AS $$
DECLARE
    v_state TEXT;
    v_msg   TEXT;
BEGIN
    BEGIN
        -- Constraint-Trigger sofort prüfen statt erst beim COMMIT
        EXECUTE 'SET CONSTRAINTS ALL IMMEDIATE';
        EXECUTE p_sql;
        RAISE EXCEPTION 'kein Fehler' USING ERRCODE = 'ZZ999';
    EXCEPTION WHEN OTHERS THEN
        v_state := SQLSTATE;
        v_msg   := SQLERRM;
    END;
    IF v_state = 'ZZ999' THEN
        v_state := '00000';
        v_msg   := 'kein Fehler, Anweisung wurde angenommen';
    END IF;
    INSERT INTO testlauf (nr, fall, erwartet, tatsaechlich, bestanden)
    VALUES (p_nr, p_fall, 'Fehler ' || p_state, v_state || ': ' || v_msg, v_state = p_state);
END;
$$;

-- Führt p_sql aus und erwartet, dass es angenommen wird. Danach muss die
-- Prüfabfrage p_check true liefern. Die Änderung wird danach verworfen.
CREATE FUNCTION pg_temp.erwarte_ok(p_nr TEXT, p_fall TEXT, p_sql TEXT, p_check TEXT DEFAULT 'SELECT true')
RETURNS void LANGUAGE plpgsql AS $$
DECLARE
    v_ok  BOOLEAN;
    v_msg TEXT;
BEGIN
    BEGIN
        EXECUTE 'SET CONSTRAINTS ALL IMMEDIATE';
        EXECUTE p_sql;
        EXECUTE p_check INTO v_ok;
        v_msg := CASE WHEN v_ok THEN 'angenommen, Prüfung erfüllt'
                      ELSE 'angenommen, Prüfung NICHT erfüllt' END;
        RAISE EXCEPTION 'zurücksetzen' USING ERRCODE = 'ZZ999';
    EXCEPTION WHEN OTHERS THEN
        IF SQLSTATE <> 'ZZ999' THEN
            v_ok  := false;
            v_msg := SQLSTATE || ': ' || SQLERRM;
        END IF;
    END;
    INSERT INTO testlauf (nr, fall, erwartet, tatsaechlich, bestanden)
    VALUES (p_nr, p_fall, 'angenommen', v_msg, coalesce(v_ok, false));
END;
$$;

-- Vergleicht ein erwartetes mit einem tatsächlichen Abfrageergebnis (als Text)
CREATE FUNCTION pg_temp.vergleiche(p_nr TEXT, p_fall TEXT, p_erwartet TEXT, p_tatsaechlich TEXT)
RETURNS void LANGUAGE sql AS $$
    INSERT INTO testlauf (nr, fall, erwartet, tatsaechlich, bestanden)
    VALUES (p_nr, p_fall, p_erwartet, coalesce(p_tatsaechlich, '(leer)'),
            p_erwartet = coalesce(p_tatsaechlich, '(leer)'));
$$;


-- =====================================================================
-- Teil A: Schlüssel, UNIQUE, CHECK, Fremdschlüssel
-- =====================================================================

-- Duplikate beim Kennzeichen (Design Log P3: zweites aktives SG 123456)
SELECT pg_temp.erwarte_fehler('V01', 'Zweites aktives Fahrzeug mit Kennzeichen SG 123456', $q$
    INSERT INTO vehicle (plate, status, current_km, next_service_km, station_id, category_id)
    VALUES ('SG 123456', 'available', 0, 15000, 1, 1)
$q$, '23505');

-- NULL ist bei plate erlaubt und zählt für UNIQUE nicht als gleicher Wert
SELECT pg_temp.erwarte_ok('V02', 'Drittes ausgemustertes Fahrzeug ohne Kennzeichen ist erlaubt', $q$
    INSERT INTO vehicle (plate, status, current_km, next_service_km, station_id, category_id)
    VALUES (NULL, 'retired', 99000, 99000, 2, 1)
$q$, $q$ SELECT count(*) = 3 FROM vehicle WHERE plate IS NULL $q$);

SELECT pg_temp.erwarte_fehler('V03', 'Ausgemustertes Fahrzeug mit Kennzeichen', $q$
    UPDATE vehicle SET status = 'retired' WHERE vehicle_id = 30
$q$, '23514');

SELECT pg_temp.erwarte_fehler('V04', 'Verfügbares Fahrzeug ohne Kennzeichen', $q$
    UPDATE vehicle SET plate = NULL WHERE vehicle_id = 30
$q$, '23514');

SELECT pg_temp.erwarte_fehler('V05', 'E-Mail mit Grossbuchstaben wird abgewiesen', $q$
    INSERT INTO member (email, first_name, last_name, licence_valid_until)
    VALUES ('Anna.Meier@example.ch', 'Anna', 'Meier', '2031-04-30')
$q$, '23514');

SELECT pg_temp.erwarte_fehler('V06', 'Gleiche E-Mail ein zweites Mal', $q$
    INSERT INTO member (email, first_name, last_name, licence_valid_until)
    VALUES ('anna.meier@example.ch', 'Anna', 'Meier-Muster', '2031-04-30')
$q$, '23505');

SELECT pg_temp.erwarte_fehler('V07', 'Gleiches Merkmal zweimal am selben Fahrzeug', $q$
    INSERT INTO vehicle_feature (vehicle_id, feature_id) VALUES (13, 1)
$q$, '23505');

-- Doppelbuchungen (Design Log P3): Fahrzeug 13 ist am 05.12. von 10 bis
-- 14 Uhr (Buchung 101) und von 14 bis 16 Uhr (Buchung 102) gebucht
SELECT pg_temp.erwarte_fehler('V08', 'Überlappende Buchung 13-15 Uhr auf Fahrzeug 13', $q$
    INSERT INTO booking (start_time, end_time, member_id, vehicle_id)
    VALUES ('2026-12-05 13:00', '2026-12-05 15:00', 2, 13)
$q$, '23P01');

SELECT pg_temp.erwarte_ok('V09', 'Direkt angrenzende Buchung 8-10 Uhr vor Buchung 101', $q$
    INSERT INTO booking (start_time, end_time, member_id, vehicle_id)
    VALUES ('2026-12-05 08:00', '2026-12-05 10:00', 2, 13)
$q$);

SELECT pg_temp.erwarte_ok('V10', 'Stornierte Buchung darf überlappen', $q$
    INSERT INTO booking (start_time, end_time, status, member_id, vehicle_id)
    VALUES ('2026-12-05 11:00', '2026-12-05 13:00', 'cancelled', 2, 13)
$q$);

SELECT pg_temp.erwarte_fehler('V11', 'Buchung mit Ende gleich Beginn', $q$
    INSERT INTO booking (start_time, end_time, member_id, vehicle_id)
    VALUES ('2026-12-20 10:00', '2026-12-20 10:00', 2, 11)
$q$, '23514');

SELECT pg_temp.erwarte_fehler('V12', 'Ungültiger Status broken', $q$
    UPDATE vehicle SET status = 'broken' WHERE vehicle_id = 10
$q$, '23514');

SELECT pg_temp.erwarte_fehler('V13', 'PLZ mit Buchstaben (90A0)', $q$
    INSERT INTO station (name, street, zip, city, capacity)
    VALUES ('Teststation', 'Teststrasse 1', '90A0', 'St. Gallen', 2)
$q$, '23514');

-- CHAR(4) füllt '900' mit einem Leerzeichen auf, der CHECK erkennt das
SELECT pg_temp.erwarte_fehler('V14', 'Dreistellige PLZ (900)', $q$
    INSERT INTO station (name, street, zip, city, capacity)
    VALUES ('Teststation', 'Teststrasse 1', '900', 'St. Gallen', 2)
$q$, '23514');

SELECT pg_temp.erwarte_fehler('V15', 'Zweiter Trip zur selben Buchung 103', $q$
    INSERT INTO trip (booking_id, actual_start, actual_end, km_start, km_end, cost)
    VALUES (103, '2026-09-05 14:00', '2026-09-05 15:00', 44447, 44460, 10.00)
$q$, '23505');

SELECT pg_temp.erwarte_fehler('V16', 'Trip mit km_end kleiner als km_start', $q$
    INSERT INTO trip (booking_id, actual_start, actual_end, km_start, km_end, cost)
    VALUES (127, '2026-11-22 10:00', '2026-11-22 14:00', 54200, 54100, 0)
$q$, '23514');

-- Design Log P3: eine Meldung bucht eine Buchung höchstens einmal um.
-- Bei den bestehenden Umbuchungen greift schon der Trigger (die Buchung
-- steht nach der Umbuchung nicht mehr auf dem beschädigten Fahrzeug bzw.
-- ist storniert). UNIQUE (report_id, booking_id) schützt den Moment davor:
-- Umbuchung protokolliert, Buchung aber noch nicht angepasst.
SELECT pg_temp.erwarte_fehler('V17', 'Zweite Umbuchung zur selben Meldung und Buchung', $q$
    INSERT INTO damage_report (reported_at, severity, description, vehicle_id, member_id)
    VALUES ('2026-12-01 09:00', 'severe', 'Test', 13, 2);
    INSERT INTO reassignment (reassigned_at, report_id, booking_id, new_vehicle_id)
    VALUES ('2026-12-01 09:10', (SELECT max(report_id) FROM damage_report), 102, NULL);
    INSERT INTO reassignment (reassigned_at, report_id, booking_id, new_vehicle_id)
    VALUES ('2026-12-01 09:20', (SELECT max(report_id) FROM damage_report), 102, NULL);
$q$, '23505');

SELECT pg_temp.erwarte_fehler('V18', 'Fahrzeug mit Buchungen löschen (RESTRICT)', $q$
    DELETE FROM vehicle WHERE vehicle_id = 10
$q$, '23503');

SELECT pg_temp.erwarte_ok('V19', 'Fahrzeug ohne Buchungen löschen, Ausstattung wird mitgelöscht (CASCADE)', $q$
    DELETE FROM vehicle WHERE vehicle_id = 32
$q$, $q$ SELECT NOT EXISTS (SELECT 1 FROM vehicle_feature WHERE vehicle_id = 32) $q$);

SELECT pg_temp.erwarte_fehler('V20', 'Verwendetes Merkmal löschen (RESTRICT)', $q$
    DELETE FROM feature WHERE name = 'Kindersitz'
$q$, '23503');

SELECT pg_temp.erwarte_fehler('V21', 'Buchung für einen nicht existierenden Member', $q$
    INSERT INTO booking (start_time, end_time, member_id, vehicle_id)
    VALUES ('2026-12-20 10:00', '2026-12-20 12:00', 999, 11)
$q$, '23503');


-- =====================================================================
-- Teil B: Trigger
-- =====================================================================

-- Regel 1: Member-Berechtigung
SELECT pg_temp.erwarte_fehler('V22', 'Gesperrter Member (Hans) bucht', $q$
    INSERT INTO booking (start_time, end_time, member_id, vehicle_id)
    VALUES ('2026-12-20 10:00', '2026-12-20 12:00', 8, 11)
$q$, 'P0001');

SELECT pg_temp.erwarte_fehler('V23', 'Member mit abgelaufenem Ausweis (Ines) bucht', $q$
    INSERT INTO booking (start_time, end_time, member_id, vehicle_id)
    VALUES ('2026-12-20 10:00', '2026-12-20 12:00', 9, 11)
$q$, 'P0001');

SELECT pg_temp.erwarte_ok('V24', 'Carla bucht am letzten Gültigkeitstag ihres Ausweises (08.12.)', $q$
    INSERT INTO booking (start_time, end_time, member_id, vehicle_id)
    VALUES ('2026-12-08 09:00', '2026-12-08 11:00', 3, 11)
$q$);

SELECT pg_temp.erwarte_fehler('V25', 'Carla bucht einen Tag nach Ablauf (09.12.)', $q$
    INSERT INTO booking (start_time, end_time, member_id, vehicle_id)
    VALUES ('2026-12-09 09:00', '2026-12-09 11:00', 3, 11)
$q$, 'P0001');

-- Regel 2: Merkmale
SELECT pg_temp.erwarte_fehler('V26', 'Kindersitz angefordert, Fahrzeug 14 hat keinen', $q$
    WITH nb AS (
        INSERT INTO booking (start_time, end_time, member_id, vehicle_id)
        VALUES ('2026-12-20 10:00', '2026-12-20 12:00', 2, 14)
        RETURNING booking_id
    )
    INSERT INTO booking_feature (booking_id, feature_id)
    SELECT booking_id, 1 FROM nb
$q$, 'P0001');

SELECT pg_temp.erwarte_ok('V27', 'Kindersitz angefordert, Fahrzeug 11 hat einen', $q$
    WITH nb AS (
        INSERT INTO booking (start_time, end_time, member_id, vehicle_id)
        VALUES ('2026-12-20 10:00', '2026-12-20 12:00', 2, 11)
        RETURNING booking_id
    )
    INSERT INTO booking_feature (booking_id, feature_id)
    SELECT booking_id, 1 FROM nb
$q$);

SELECT pg_temp.erwarte_fehler('V28', 'Buchung 101 (Kindersitz) auf Fahrzeug 14 ohne Kindersitz verschieben', $q$
    UPDATE booking SET vehicle_id = 14 WHERE booking_id = 101
$q$, 'P0001');

-- Regel 3: Umbuchungen. Für die Tests wird ein schwerer Schaden an
-- Fahrzeug 13 gemeldet, Buchung 102 (Fahrzeug 13) soll umgebucht werden.
SELECT pg_temp.erwarte_fehler('V29', 'Ersatzfahrzeug mit anderer Kategorie (Kleinwagen 11)', $q$
    INSERT INTO damage_report (reported_at, severity, description, vehicle_id, member_id)
    VALUES ('2026-12-01 09:00', 'severe', 'Test', 13, 2);
    INSERT INTO reassignment (reassigned_at, report_id, booking_id, new_vehicle_id)
    VALUES ('2026-12-01 09:10', (SELECT max(report_id) FROM damage_report), 102, 11);
$q$, 'P0001');

SELECT pg_temp.erwarte_fehler('V30', 'Ersatzfahrzeug an anderer Station (Kombi 22 in Wattwil)', $q$
    INSERT INTO damage_report (reported_at, severity, description, vehicle_id, member_id)
    VALUES ('2026-12-01 09:00', 'severe', 'Test', 13, 2);
    INSERT INTO reassignment (reassigned_at, report_id, booking_id, new_vehicle_id)
    VALUES ('2026-12-01 09:10', (SELECT max(report_id) FROM damage_report), 102, 22);
$q$, 'P0001');

SELECT pg_temp.erwarte_fehler('V31', 'Ersatzfahrzeug ist das beschädigte Fahrzeug selbst', $q$
    INSERT INTO damage_report (reported_at, severity, description, vehicle_id, member_id)
    VALUES ('2026-12-01 09:00', 'severe', 'Test', 13, 2);
    INSERT INTO reassignment (reassigned_at, report_id, booking_id, new_vehicle_id)
    VALUES ('2026-12-01 09:10', (SELECT max(report_id) FROM damage_report), 102, 13);
$q$, 'P0001');

SELECT pg_temp.erwarte_fehler('V32', 'Ersatzfahrzeug ist ausser Betrieb (Kombi 12)', $q$
    INSERT INTO damage_report (reported_at, severity, description, vehicle_id, member_id)
    VALUES ('2026-12-01 09:00', 'severe', 'Test', 13, 2);
    INSERT INTO reassignment (reassigned_at, report_id, booking_id, new_vehicle_id)
    VALUES ('2026-12-01 09:10', (SELECT max(report_id) FROM damage_report), 102, 12);
$q$, 'P0001');

-- Buchung 102 fordert Winterreifen an, Fahrzeug 14 hat sie: auch der
-- Merkmal-Trigger beim anschliessenden Fahrzeugwechsel ist erfüllt
SELECT pg_temp.erwarte_ok('V33', 'Korrekte Umbuchung auf Kombi 14 an derselben Station', $q$
    INSERT INTO damage_report (reported_at, severity, description, vehicle_id, member_id)
    VALUES ('2026-12-01 09:00', 'severe', 'Test', 13, 2);
    INSERT INTO reassignment (reassigned_at, report_id, booking_id, new_vehicle_id)
    VALUES ('2026-12-01 09:10', (SELECT max(report_id) FROM damage_report), 102, 14);
    UPDATE booking SET vehicle_id = 14 WHERE booking_id = 102;
$q$, $q$ SELECT vehicle_id = 14 FROM booking WHERE booking_id = 102 $q$);

SELECT pg_temp.erwarte_fehler('V34', 'Umbuchung bei leichtem Schaden (Meldung 6)', $q$
    INSERT INTO reassignment (reassigned_at, report_id, booking_id, new_vehicle_id)
    VALUES ('2026-11-29 13:00', 6, 136, NULL)
$q$, 'P0001');

SELECT pg_temp.erwarte_fehler('V35', 'Umbuchung einer Buchung, die nicht zum beschädigten Fahrzeug gehört', $q$
    INSERT INTO reassignment (reassigned_at, report_id, booking_id, new_vehicle_id)
    VALUES ('2026-11-28 08:00', 7, 102, NULL)
$q$, 'P0001');


SELECT pg_temp.erwarte_fehler('V36', 'Umbuchung einer stornierten Buchung (Meldung 7, Buchung 111)', $q$
    INSERT INTO reassignment (reassigned_at, report_id, booking_id, new_vehicle_id)
    VALUES ('2026-11-28 08:00', 7, 111, NULL)
$q$, 'P0001');

-- Buchung 101 auf Fahrzeug 13 beginnt am 05.12. um 10 Uhr, die Meldung
-- kommt erst um 15 Uhr: die Buchung läuft bereits und wird nicht umgebucht
SELECT pg_temp.erwarte_fehler('V37', 'Umbuchung einer Buchung, die vor der Meldung beginnt', $q$
    INSERT INTO damage_report (reported_at, severity, description, vehicle_id, member_id)
    VALUES ('2026-12-05 15:00', 'severe', 'Test', 13, 1);
    INSERT INTO reassignment (reassigned_at, report_id, booking_id, new_vehicle_id)
    VALUES ('2026-12-05 15:10', (SELECT max(report_id) FROM damage_report), 101, NULL);
$q$, 'P0001');

-- Regel 2 auf vehicle_feature: Fahrzeug 13 braucht den Kindersitz für
-- die Buchungen 101 und 139, den Veloträger braucht keine Buchung
SELECT pg_temp.erwarte_fehler('V38', 'Kindersitz von Fahrzeug 13 entfernen (Buchungen 101, 139)', $q$
    DELETE FROM vehicle_feature WHERE vehicle_id = 13 AND feature_id = 1
$q$, 'P0001');

SELECT pg_temp.erwarte_ok('V39', 'Veloträger von Fahrzeug 13 entfernen (von keiner Buchung angefordert)', $q$
    DELETE FROM vehicle_feature WHERE vehicle_id = 13 AND feature_id = 3
$q$);

-- Regel 4: Schäden und Umbuchungen bleiben unverändert
SELECT pg_temp.erwarte_fehler('V40', 'Schadensmeldung löschen', $q$
    DELETE FROM damage_report WHERE report_id = 1
$q$, 'P0001');

SELECT pg_temp.erwarte_fehler('V41', 'Schweregrad einer Schadensmeldung ändern', $q$
    UPDATE damage_report SET severity = 'minor' WHERE report_id = 7
$q$, 'P0001');

SELECT pg_temp.erwarte_fehler('V42', 'Umbuchung löschen', $q$
    DELETE FROM reassignment WHERE reassignment_id = 3
$q$, 'P0001');

SELECT pg_temp.erwarte_fehler('V43', 'Ersatzfahrzeug einer Umbuchung nachträglich ändern', $q$
    UPDATE reassignment SET new_vehicle_id = 14 WHERE reassignment_id = 3
$q$, 'P0001');

SELECT pg_temp.erwarte_ok('V44', 'Karin wurde benachrichtigt: member_notified von false auf true', $q$
    UPDATE reassignment SET member_notified = true WHERE reassignment_id = 4
$q$, $q$ SELECT member_notified FROM reassignment WHERE reassignment_id = 4 $q$);

SELECT pg_temp.erwarte_fehler('V45', 'member_notified von true zurück auf false', $q$
    UPDATE reassignment SET member_notified = false WHERE reassignment_id = 3
$q$, 'P0001');


-- =====================================================================
-- Teil C: Abfragen
-- =====================================================================

-- V46 - V50: Q3 mit verschiedenen Suchparametern. Gleiche Logik wie Q3,
-- aber mehrere Suchen auf einmal (eine Zeile pro Fall).
CREATE TEMP TABLE q3_faelle AS
WITH params (fall, station_id, category_name, wanted_start, wanted_end, features) AS (
    VALUES
    ('leer',     1, 'Kombi', TIMESTAMPTZ '2026-12-05 11:00', TIMESTAMPTZ '2026-12-05 15:00', ARRAY['Kindersitz', 'Winterreifen']),
    ('nach_Q4',  1, 'Kombi', TIMESTAMPTZ '2026-12-05 16:00', TIMESTAMPTZ '2026-12-05 18:00', ARRAY['Kindersitz', 'Winterreifen']),
    ('einer',    2, 'Kombi', TIMESTAMPTZ '2026-12-06 08:00', TIMESTAMPTZ '2026-12-06 12:00', ARRAY['Kindersitz']),
    ('mehrere',  2, 'Kombi', TIMESTAMPTZ '2026-12-08 10:00', TIMESTAMPTZ '2026-12-08 14:00', ARRAY['Kindersitz']),
    ('rampe',    1, 'Kombi', TIMESTAMPTZ '2026-12-20 10:00', TIMESTAMPTZ '2026-12-20 12:00', ARRAY['Rollstuhlrampe'])
)
SELECT p.fall,
       (SELECT string_agg(v.vehicle_id::text, ',' ORDER BY v.vehicle_id)
        FROM vehicle v
        JOIN category c ON c.category_id = v.category_id AND c.name = p.category_name
        WHERE v.station_id = p.station_id
          AND v.status = 'available'
          AND NOT EXISTS (
              SELECT 1 FROM booking b
              WHERE b.vehicle_id = v.vehicle_id
                AND b.status <> 'cancelled'
                AND b.start_time < p.wanted_end
                AND b.end_time   > p.wanted_start)
          AND NOT EXISTS (
              SELECT 1 FROM feature f
              WHERE f.name = ANY (p.features)
                AND NOT EXISTS (
                    SELECT 1 FROM vehicle_feature vf
                    WHERE vf.vehicle_id = v.vehicle_id
                      AND vf.feature_id = f.feature_id))
       ) AS treffer
FROM params p;

SELECT pg_temp.vergleiche('V46', 'Q3 leeres Ergebnis: St. Gallen, Kombi, 05.12. 11-15 Uhr',
    '(leer)', (SELECT treffer FROM q3_faelle WHERE fall = 'leer'));
SELECT pg_temp.vergleiche('V47', 'Q3 nach der Buchung aus Q4: 16-18 Uhr ist jetzt belegt',
    '(leer)', (SELECT treffer FROM q3_faelle WHERE fall = 'nach_Q4'));
SELECT pg_temp.vergleiche('V48', 'Q3 genau ein Treffer: Wattwil, Kombi mit Kindersitz, 06.12. 8-12 Uhr',
    '22', (SELECT treffer FROM q3_faelle WHERE fall = 'einer'));
SELECT pg_temp.vergleiche('V49', 'Q3 mehrere Treffer: Wattwil, Kombi mit Kindersitz, 08.12. 10-14 Uhr',
    '21,22', (SELECT treffer FROM q3_faelle WHERE fall = 'mehrere'));
SELECT pg_temp.vergleiche('V50', 'Q3 Merkmal, das kein Fahrzeug hat (Rollstuhlrampe)',
    '(leer)', (SELECT treffer FROM q3_faelle WHERE fall = 'rampe'));

-- Duplikate im Ergebnis: "Wer hat schon einen Kombi gebucht?" liefert ohne
-- DISTINCT eine Zeile pro Buchung und nicht pro Person
SELECT pg_temp.vergleiche('V51', 'Kombi-Bucher: Zeilen ohne DISTINCT / Personen mit DISTINCT',
    '20 / 9',
    (SELECT count(*) || ' / ' || count(DISTINCT b.member_id)
     FROM booking b
     JOIN vehicle v ON v.vehicle_id = b.vehicle_id
     WHERE v.category_id = 2));

-- NULL in new_vehicle_id: COUNT(*) zählt alle Umbuchungen, COUNT(Spalte)
-- nur die mit Ersatzfahrzeug; die Differenz sind die Stornierungen
SELECT pg_temp.vergleiche('V52', 'Umbuchungen gesamt / mit Ersatzfahrzeug / storniert',
    '4 / 3 / 1',
    (SELECT count(*) || ' / ' || count(new_vehicle_id) || ' / ' || (count(*) - count(new_vehicle_id))
     FROM reassignment));

-- Join-Vervielfachung: Werden Trips und Schadensmeldungen in einer
-- Query zusammen gejoint, erscheint jeder Trip einmal pro Meldung seines
-- Fahrzeugs und jede Meldung einmal pro Trip. Q11 aggregiert deshalb
-- zuerst getrennt in zwei CTEs.
SELECT pg_temp.vergleiche('V53', 'Kombi: km und schwere Schäden, korrekt (Q11) gegen naiven Join',
    'korrekt 2051 km / 3 schwere, naiv 2521 km / 7 schwere',
    (SELECT 'korrekt ' || q.km || ' km / ' || q.schwere || ' schwere, naiv '
            || n.km || ' km / ' || n.schwere || ' schwere'
     FROM
        (SELECT (SELECT sum(t.km_end - t.km_start)
                 FROM trip t JOIN booking b ON b.booking_id = t.booking_id
                 JOIN vehicle v ON v.vehicle_id = b.vehicle_id
                 WHERE v.category_id = 2) AS km,
                (SELECT count(*) FROM damage_report d
                 JOIN vehicle v ON v.vehicle_id = d.vehicle_id
                 WHERE v.category_id = 2 AND d.severity = 'severe') AS schwere) q,
        -- falsch: alles in einem Join
        (SELECT sum(t.km_end - t.km_start) AS km,
                sum(CASE WHEN d.severity = 'severe' THEN 1 ELSE 0 END) AS schwere
         FROM trip t
         JOIN booking b ON b.booking_id = t.booking_id
         JOIN vehicle v ON v.vehicle_id = b.vehicle_id
         LEFT JOIN damage_report d ON d.vehicle_id = v.vehicle_id
         WHERE v.category_id = 2) n));

-- Plausibel, aber falsch (a): Bei Buchungen über die Monatsgrenze ist
-- "Startmonat" eine Vereinfachung, wird separat unter G4 gezeigt.

-- Plausibel, aber falsch (b): NOT IN mit NULL in der Unterabfrage.
-- "Welche Fahrzeuge waren noch nie Ersatzfahrzeug?" new_vehicle_id ist
-- bei Stornierungen NULL. x NOT IN (13, 21, 22, NULL) ist für kein x
-- TRUE, sondern UNKNOWN, deshalb liefert NOT IN gar keine Zeilen.
SELECT pg_temp.vergleiche('V54', 'Nie Ersatzfahrzeug: NOT IN (falsch) / NOT EXISTS (richtig)',
    '0 / 12',
    (SELECT (SELECT count(*) FROM vehicle v
             WHERE v.vehicle_id NOT IN (SELECT r.new_vehicle_id FROM reassignment r))
            || ' / ' ||
            (SELECT count(*) FROM vehicle v
             WHERE NOT EXISTS (SELECT 1 FROM reassignment r WHERE r.new_vehicle_id = v.vehicle_id))));

-- Plausibel, aber falsch (c): Zeitfilter im WHERE statt in der
-- ON-Bedingung macht den LEFT JOIN von Q9 zu einem INNER JOIN, die
-- Kategorie ohne Fahrten verschwindet (NULL >= Datum ist UNKNOWN)
SELECT pg_temp.vergleiche('V55', 'Q9 Zeilen: Filter in ON (richtig) / Filter in WHERE (falsch)',
    '4 / 3',
    (SELECT
        (SELECT count(*) FROM (
            SELECT c.category_id
            FROM category c
            LEFT JOIN vehicle v ON v.category_id = c.category_id
            LEFT JOIN booking b ON b.vehicle_id = v.vehicle_id
            LEFT JOIN trip t ON t.booking_id = b.booking_id
                            AND t.actual_start >= TIMESTAMPTZ '2026-11-01'
                            AND t.actual_start <  TIMESTAMPTZ '2026-12-01'
            GROUP BY c.category_id) x)
        || ' / ' ||
        (SELECT count(*) FROM (
            SELECT c.category_id
            FROM category c
            LEFT JOIN vehicle v ON v.category_id = c.category_id
            LEFT JOIN booking b ON b.vehicle_id = v.vehicle_id
            LEFT JOIN trip t ON t.booking_id = b.booking_id
            WHERE t.actual_start >= TIMESTAMPTZ '2026-11-01'
              AND t.actual_start <  TIMESTAMPTZ '2026-12-01'
            GROUP BY c.category_id) y)));

-- Plausibel, aber falsch (d): IN statt relationaler Division. Gesucht
-- sind Kombis in St. Gallen mit Anhängerkupplung UND Veloträger (wie
-- Buchung 111). IN liefert jedes Fahrzeug mit mindestens einem Merkmal.
SELECT pg_temp.vergleiche('V56', 'Anhängerkupplung und Veloträger: IN (falsch) / Division (richtig)',
    '12,13,14 / 12',
    (SELECT
        (SELECT string_agg(DISTINCT v.vehicle_id::text, ',')
         FROM vehicle v
         JOIN vehicle_feature vf ON vf.vehicle_id = v.vehicle_id
         JOIN feature f ON f.feature_id = vf.feature_id
         WHERE v.station_id = 1 AND v.category_id = 2
           AND f.name IN ('Anhängerkupplung', 'Veloträger'))
        || ' / ' ||
        (SELECT string_agg(v.vehicle_id::text, ',' ORDER BY v.vehicle_id)
         FROM vehicle v
         WHERE v.station_id = 1 AND v.category_id = 2
           AND NOT EXISTS (
               SELECT 1 FROM feature f
               WHERE f.name IN ('Anhängerkupplung', 'Veloträger')
                 AND NOT EXISTS (
                     SELECT 1 FROM vehicle_feature vf
                     WHERE vf.vehicle_id = v.vehicle_id
                       AND vf.feature_id = f.feature_id)))));

-- Plausibel, aber falsch (e): Überschneidung mit BETWEEN. Ist Fahrzeug 13
-- am 05.12. von 8 bis 10 Uhr frei? BETWEEN schliesst die Grenzen ein,
-- Buchung 101 beginnt um 10:00 und gilt fälschlich als Konflikt. Richtig
-- ist der halboffene Vergleich wie in Q3 und im EXCLUDE-Constraint.
SELECT pg_temp.vergleiche('V57', 'Fahrzeug 13, 05.12. 8-10 Uhr: BETWEEN (falsch) / halboffen (richtig)',
    'belegt / frei',
    (SELECT
        CASE WHEN EXISTS (
            SELECT 1 FROM booking b
            WHERE b.vehicle_id = 13 AND b.status <> 'cancelled'
              AND (b.start_time BETWEEN TIMESTAMPTZ '2026-12-05 08:00' AND TIMESTAMPTZ '2026-12-05 10:00'
                OR b.end_time BETWEEN TIMESTAMPTZ '2026-12-05 08:00' AND TIMESTAMPTZ '2026-12-05 10:00'))
             THEN 'belegt' ELSE 'frei' END
        || ' / ' ||
        CASE WHEN EXISTS (
            SELECT 1 FROM booking b
            WHERE b.vehicle_id = 13 AND b.status <> 'cancelled'
              AND b.start_time < TIMESTAMPTZ '2026-12-05 10:00'
              AND b.end_time   > TIMESTAMPTZ '2026-12-05 08:00')
             THEN 'belegt' ELSE 'frei' END));

-- Erwartete Ergebnisse der übrigen zentralen Queries
SELECT pg_temp.vergleiche('V58', 'Q4 hat Buchung 139 mit Kindersitz und Winterreifen angelegt',
    '139: Kindersitz, Winterreifen',
    (SELECT b.booking_id || ': ' || string_agg(f.name, ', ' ORDER BY f.name)
     FROM booking b
     JOIN booking_feature bf ON bf.booking_id = b.booking_id
     JOIN feature f ON f.feature_id = bf.feature_id
     WHERE b.member_id = 4 AND b.vehicle_id = 13 AND b.start_time = TIMESTAMPTZ '2026-12-05 16:00'
     GROUP BY b.booking_id));

SELECT pg_temp.vergleiche('V59', 'Q6: Trip 124 abgerechnet, Fahrzeug 20 nachgeführt, Buchung abgeschlossen',
    '55.67 / 9046 / completed',
    (SELECT t.cost || ' / ' || v.current_km || ' / ' || b.status
     FROM trip t
     JOIN booking b ON b.booking_id = t.booking_id
     JOIN vehicle v ON v.vehicle_id = b.vehicle_id
     WHERE t.booking_id = 124));

-- Erwartungswert von Hand aus den Testdaten: St. Gallen, Kombi hat die
-- Fahrten 109 (91.13), 110 (133.17), 112 (301.00), 114 (274.00) und
-- 115 (243.00), zusammen 1042.30. Beispiel 109: 3.83 h * 10.00 + 88 km * 0.60
SELECT pg_temp.vergleiche('V60', 'Q8: Gruppen und Umsatz St. Gallen / Kombi',
    '8 Gruppen, St. Gallen Bahnhof / Kombi: 5 Fahrten, 1042.30',
    (SELECT count(*) || ' Gruppen, ' || string_agg(
                CASE WHEN station = 'St. Gallen Bahnhof' AND kategorie = 'Kombi'
                     THEN station || ' / ' || kategorie || ': ' || fahrten || ' Fahrten, ' || umsatz END, '')
     FROM (
        SELECT s.name AS station, c.name AS kategorie, count(*) AS fahrten, sum(t.cost) AS umsatz
        FROM trip t
        JOIN booking  b ON b.booking_id  = t.booking_id
        JOIN vehicle  v ON v.vehicle_id  = b.vehicle_id
        JOIN station  s ON s.station_id  = v.station_id
        JOIN category c ON c.category_id = v.category_id
        GROUP BY s.station_id, s.name, c.category_id, c.name) g));

SELECT pg_temp.vergleiche('V61', 'Q10: Servicefällige Fahrzeuge, Grenze 1000 km inklusive, ohne retired',
    '13,32,10,15,21,23',
    (SELECT string_agg(vehicle_id::text, ',' ORDER BY next_service_km - current_km, vehicle_id)
     FROM vehicle
     WHERE status <> 'retired'
       AND next_service_km - current_km <= 1000));

SELECT pg_temp.vergleiche('V62', 'Q13a: Offene Benachrichtigungen',
    '111 (storniert)',
    (SELECT string_agg(booking_id || ' (' || ergebnis || ')', ', ')
     FROM reassignment_log
     WHERE NOT member_notified));

SELECT pg_temp.vergleiche('V63', 'Q14a: Member ohne Buchung',
    '10',
    (SELECT string_agg(m.member_id::text, ',')
     FROM member m
     WHERE NOT EXISTS (SELECT 1 FROM booking b WHERE b.member_id = m.member_id)));


SELECT pg_temp.vergleiche('V64', 'Q1: Fahrzeuge in Betrieb in Wattwil, ohne retired',
    '20,21,22,23',
    (SELECT string_agg(vehicle_id::text, ',' ORDER BY category_id, plate)
     FROM vehicle
     WHERE station_id = 2 AND status = 'available'));

SELECT pg_temp.vergleiche('V65', 'Q2: Buchungen von Anna, nach Beginn sortiert, offene Fahrt ohne Kosten',
    '103 (61.00), 129 (315.50), 118 (238.00), 101 (offen)',
    (SELECT string_agg(b.booking_id || ' (' || coalesce(t.cost::text, 'offen') || ')', ', ' ORDER BY b.start_time)
     FROM member m
     JOIN booking b ON b.member_id = m.member_id
     LEFT JOIN trip t ON t.booking_id = b.booking_id
     WHERE m.email = 'anna.meier@example.ch'));

SELECT pg_temp.vergleiche('V66', 'Q12: Top 3 nach Umsatz je Kategorie',
    'Kleinwagen: 10,11,20 | Kombi: 14,22,21 | Transporter: 15,23',
    (SELECT string_agg(kategorie || ': ' || fahrzeuge, ' | ' ORDER BY kategorie)
     FROM (
        SELECT c.name AS kategorie, string_agg(rk.vehicle_id::text, ',' ORDER BY rk.rang, rk.vehicle_id) AS fahrzeuge
        FROM (
            SELECT v.vehicle_id, v.category_id,
                   RANK() OVER (PARTITION BY v.category_id ORDER BY sum(t.cost) DESC) AS rang
            FROM trip t
            JOIN booking b ON b.booking_id = t.booking_id
            JOIN vehicle v ON v.vehicle_id = b.vehicle_id
            GROUP BY v.vehicle_id, v.category_id) rk
        JOIN category c ON c.category_id = rk.category_id
        WHERE rk.rang <= 3
        GROUP BY c.name) x));

SELECT pg_temp.vergleiche('V67', 'Q14b: Fahrzeuge in Betrieb ohne Fahrt im November',
    '14,21,32',
    (SELECT string_agg(vehicle_id::text, ',' ORDER BY vehicle_id)
     FROM (
        SELECT vehicle_id FROM vehicle WHERE status <> 'retired'
        EXCEPT
        SELECT b.vehicle_id
        FROM trip t
        JOIN booking b ON b.booking_id = t.booking_id
        WHERE t.actual_start >= TIMESTAMPTZ '2026-11-01'
          AND t.actual_start <  TIMESTAMPTZ '2026-12-01') x));


-- =====================================================================
-- Teil D: Bewusste Grenzen des Schemas (Counterexamples)
-- "bestanden" heisst hier: die Grenze verhält sich so, wie wir sie
-- beschrieben haben. Diese Fälle schützt die Datenbank NICHT.
-- =====================================================================

-- G1: Der Status des Fahrzeugs wird beim Buchen nicht geprüft. Q3 bietet
-- solche Fahrzeuge nicht an, ein direktes INSERT wird aber angenommen.
SELECT pg_temp.erwarte_ok('G1', 'Grenze: Buchung auf Fahrzeug 32 (ausser Betrieb) wird angenommen', $q$
    INSERT INTO booking (start_time, end_time, member_id, vehicle_id)
    VALUES ('2026-12-20 10:00', '2026-12-20 12:00', 2, 32)
$q$);

-- G2: Trip und Buchung werden nicht gegeneinander geprüft: weder der
-- Status der Buchung noch, ob km_start zum Kilometerstand des Fahrzeugs
-- passt. Das stellt der Ablauf in Q6 sicher, nicht das Schema.
SELECT pg_temp.erwarte_ok('G2', 'Grenze: Trip zur stornierten Buchung 127 wird angenommen', $q$
    INSERT INTO trip (booking_id, actual_start, actual_end, km_start, km_end, cost)
    VALUES (127, '2026-11-22 10:00', '2026-11-22 14:00', 54200, 54250, 70.00)
$q$);

-- G3: Die Kapazität der Station wird nicht gegen die Anzahl Fahrzeuge geprüft
SELECT pg_temp.vergleiche('G3', 'Grenze: Lichtensteig hat mehr aktive Fahrzeuge als Plätze',
    '3 Fahrzeuge / Kapazität 2',
    (SELECT count(*) || ' Fahrzeuge / Kapazität ' || s.capacity
     FROM station s
     JOIN vehicle v ON v.station_id = s.station_id AND v.status <> 'retired'
     WHERE s.station_id = 3
     GROUP BY s.capacity));

-- G4: Q7 ordnet Buchung 115 ganz dem Oktober zu, tatsächlich liegen
-- 4 Stunden im Oktober und 10 im November
SELECT pg_temp.vergleiche('G4', 'Grenze: Buchung 115 in Q7 (Okt/Nov) gegen tatsächliche Aufteilung',
    'Q7 14 / 0, tatsächlich 4 / 10',
    (SELECT 'Q7 ' || round(extract(epoch FROM end_time - start_time) / 3600) || ' / 0, tatsächlich '
            || round(extract(epoch FROM TIMESTAMPTZ '2026-11-01' - start_time) / 3600) || ' / '
            || round(extract(epoch FROM end_time - TIMESTAMPTZ '2026-11-01') / 3600)
     FROM booking
     WHERE booking_id = 115));

-- G5: cost wird gespeichert und vom Schema nicht gegen die Tarife geprüft
-- (gewollt, Design Log P3). Nachrechnung mit den heutigen Tarifen:
SELECT pg_temp.vergleiche('G5', 'Nachrechnung: Trips, deren cost nicht zu den Tarifen passt',
    '0',
    (SELECT count(*)::text
     FROM trip t
     JOIN booking  b ON b.booking_id  = t.booking_id
     JOIN vehicle  v ON v.vehicle_id  = b.vehicle_id
     JOIN category c ON c.category_id = v.category_id
     WHERE t.cost <> round(extract(epoch FROM t.actual_end - t.actual_start) / 3600 * c.hourly_rate
                           + (t.km_end - t.km_start) * c.km_rate, 2)));


-- G6: Umbuchung und Buchung werden nicht gegeneinander geprüft. Die
-- Umbuchung wird protokolliert, die Buchung bleibt aber auf dem alten
-- Fahrzeug, wenn das UPDATE danach fehlt. Ein einfacher Vergleich
-- booking.vehicle_id = new_vehicle_id ginge nicht, weil eine Buchung
-- mehrfach umgebucht werden kann (Buchung 131). Beides muss in einer
-- Transaktion laufen, das ist Thema von P5.
SELECT pg_temp.erwarte_ok('G6', 'Grenze: Umbuchung auf 14 protokolliert, Buchung 102 bleibt auf 13', $q$
    INSERT INTO damage_report (reported_at, severity, description, vehicle_id, member_id)
    VALUES ('2026-12-01 09:00', 'severe', 'Test', 13, 2);
    INSERT INTO reassignment (reassigned_at, report_id, booking_id, new_vehicle_id)
    VALUES ('2026-12-01 09:10', (SELECT max(report_id) FROM damage_report), 102, 14);
$q$, $q$ SELECT vehicle_id = 13 FROM booking WHERE booking_id = 102 $q$);

-- G7: Für das Ausmustern eines Fahrzeugs mit künftigen Buchungen gibt es
-- in P1 bis P3 keine Regel. Die Datenbank nimmt es an, die Buchungen
-- bleiben bestehen.
SELECT pg_temp.erwarte_ok('G7', 'Grenze: Fahrzeug 13 mit bestätigten Buchungen wird ausgemustert', $q$
    UPDATE vehicle SET status = 'retired', plate = NULL WHERE vehicle_id = 13
$q$, $q$ SELECT EXISTS (SELECT 1 FROM booking WHERE vehicle_id = 13 AND status = 'confirmed') $q$);


-- =====================================================================
-- Übersicht
-- =====================================================================
SELECT nr,
       fall,
       erwartet,
       tatsaechlich,
       CASE WHEN bestanden THEN 'ok' ELSE 'FEHLER' END AS ergebnis
FROM testlauf
ORDER BY lauf_nr;

SELECT sum(CASE WHEN bestanden THEN 1 ELSE 0 END) || ' von ' || count(*) || ' Tests bestanden' AS zusammenfassung
FROM testlauf;
