-- =====================================================================
-- Carsharing-Datenbank: Validierung und erwartete Fehlerfälle
--
-- Voraussetzung: 01_schema.sql, 02_test_data.sql und 03_queries.sql
-- wurden in dieser Reihenfolge ausgeführt. Die Tests in Teil C rufen die
-- Views und Funktionen aus 03 auf, prüfen also genau die Abfragen von
-- dort. Einige Tests prüfen ausserdem den Zustand nach Q4 bis Q6.
--
-- Jeder Test schreibt eine Zeile in die temporäre Tabelle testlauf.
-- Datenänderungen in Tests werden immer zurückgesetzt, die Testdaten
-- bleiben also unverändert und das Skript kann wiederholt werden.
-- Am Schluss stehen die Übersicht aller Tests und eine Kontrolle, die
-- mit einem Fehler abbricht, wenn ein Test fehlschlägt oder fehlt.
--
-- Teil A  Schlüssel, UNIQUE, CHECK, Fremdschlüssel        V01 - V09
-- Teil B  Trigger                                         V10 - V19
-- Teil C  Ergebnisse der Abfragen aus 03                  V20 - V36
-- Teil D  falsche Formulierungen im Vergleich             V37 - V42
-- Teil E  bewusste Grenzen des Schemas                    G1  - G5
-- =====================================================================

SET client_encoding = 'UTF8';
SET TIME ZONE 'Europe/Zurich';
SET search_path TO carsharing, public;
SET client_min_messages = warning;


-- ---------------------------------------------------------------------
-- Behauptungen zu den Abfragen aus 03_queries.sql
-- "Tatsächlich" ist das Ergebnis unseres Laufs vom 29.11.2026. Bei jedem
-- neuen Lauf zeigt die Übersicht am Schluss die aktuellen Werte.
--
-- | Query | Behauptung                                       | Testdaten                                                     | Erwartet                             | Tatsächlich            | Schluss            |
-- |-------|--------------------------------------------------|---------------------------------------------------------------|--------------------------------------|------------------------|--------------------|
-- | Q1    | nur Fahrzeuge in Betrieb                         | Wattwil: 24 retired; Lichtensteig: 32 ausser Betrieb          | 20, 21, 22, 23 und 30, 31            | gleich (V20)           | korrekt            |
-- | Q2    | alle Buchungen eines Members, offene ohne Kosten | Anna: 3 abgeschlossene, 1 künftige Buchung                    | 103, 129, 118, 101 (offen)           | gleich (V21)           | korrekt            |
-- | Q3    | leer / genau ein / mehrere Treffer               | St. Gallen 05.12. 11-15 Uhr / Wattwil 06.12. / Wattwil 08.12. | leer / 22 / 21, 22                   | gleich (V22, V23, V24) | korrekt            |
-- | Q3    | angrenzende Buchung ist keine Überschneidung     | Fahrzeug 13, 05.12. 8-10 Uhr, Buchung 101 ab 10:00            | frei                                 | frei (V42)             | korrekt            |
-- | Q4    | Buchung und Merkmale zusammen angelegt           | Daniel, Fahrzeug 13, 05.12. 16-18 Uhr                         | Kindersitz, Winterreifen             | gleich (V25)           | korrekt            |
-- | Q5    | Stornierung trifft genau Buchung 116             | Buchung 116 bestätigt                                         | cancelled                            | cancelled (V26)        | korrekt            |
-- | Q6    | Trip, km-Stand und Status nachgeführt            | Buchung 124, Rückgabe 12:10 mit 9046 km                       | 55.67 / 9046 / completed             | gleich (V27)           | korrekt            |
-- | Q7    | Startmonat zählt, Stornos nicht                  | Fahrzeug 14: 114, 115 (Monatsgrenze), 116 storniert           | Sep 12 h, Okt 14 h                   | gleich (V28)           | korrekt, Grenze G4 |
-- | Q8    | richtige Gruppen und Summen                      | St. Gallen / Kombi: Fahrten 109, 110, 112, 114, 115           | 8 Gruppen, 5 Fahrten, 1042.30        | gleich (V29)           | korrekt            |
-- | Q9    | Kategorie ohne Fahrten bleibt mit 0              | November, Elektro-Kleinwagen ohne Fahrzeuge                   | 4 Zeilen, Kombi 665.70 ... Elektro 0 | gleich (V30, V40)      | korrekt            |
-- | Q10   | Grenze 1000 km inklusive, retired fehlt          | Fahrzeug 23 genau 1000 km, 24 retired                         | 13, 32, 10, 15, 21, 23               | gleich (V31)           | korrekt            |
-- | Q11   | keine Vervielfachung durch den Join              | Kombi: 6 Fahrzeuge mit Fahrten, 5 Meldungen                   | 2051 km, 3 schwere, 1.463            | gleich (V32, V38)      | korrekt            |
-- | Q12   | Top 3 je Kategorie, Anteil in Prozent            | Transporter hat nur 2 Fahrzeuge                               | 10, 11, 20 / 14, 22, 21 / 15, 23     | gleich (V33)           | korrekt            |
-- | Q13   | offene Benachrichtigungen, Verlauf               | 4 Umbuchungen, Buchung 131 zweimal umgebucht                  | 111; 22 -> 21 -> 22                  | gleich (V34)           | korrekt            |
-- | Q14a  | Anti-Join findet Member ohne Buchung             | Jonas hat nie gebucht                                         | Member 10                            | 10 (V35, V39)          | korrekt            |
-- | Q14b  | EXCEPT findet Fahrzeuge ohne Novemberfahrt       | Fahrt 115 beginnt am 31.10.                                   | 14, 21, 32                           | gleich (V36)           | korrekt            |
-- ---------------------------------------------------------------------


-- ---------------------------------------------------------------------
-- Hilfsmittel für die Tests (nur temporär, nicht Teil des Schemas).
-- DROP und CREATE OR REPLACE, damit das Skript auch mehrmals in derselben
-- Sitzung läuft (z. B. in DataGrip, wo die Verbindung offen bleibt).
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
-- Mehrere erlaubte SQLSTATEs werden mit Komma getrennt angegeben.
-- p_like prüft zusätzlich die Fehlermeldung (Constraint-Name oder Text
-- aus dem Trigger), damit nicht ein anderer Fehler mit demselben Code
-- als Erfolg zählt.
-- Wichtige SQLSTATEs: 23505 unique_violation, 23514 check_violation,
-- 23P01 exclusion_violation, 23503 foreign_key_violation,
-- 23001 restrict_violation, P0001 Fehler aus unseren Triggern.
-- Läuft p_sql ohne Fehler durch, wird mit ZZ999 abgebrochen, damit auch
-- dann nichts gespeichert bleibt.
CREATE OR REPLACE FUNCTION pg_temp.erwarte_fehler(p_nr TEXT, p_fall TEXT, p_sql TEXT, p_state TEXT, p_like TEXT)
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
    VALUES (p_nr, p_fall,
            'Fehler ' || replace(p_state, ',', ' oder ') || ', Meldung enthält "' || replace(p_like, '%', '') || '"',
            v_state || ': ' || v_msg,
            v_state = ANY (string_to_array(p_state, ',')) AND v_msg LIKE p_like);
END;
$$;

-- Führt p_sql aus und erwartet, dass es angenommen wird. Danach muss die
-- Prüfabfrage p_check true liefern. Die Änderung wird danach verworfen.
CREATE OR REPLACE FUNCTION pg_temp.erwarte_ok(p_nr TEXT, p_fall TEXT, p_sql TEXT, p_check TEXT DEFAULT 'SELECT true')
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
CREATE OR REPLACE FUNCTION pg_temp.vergleiche(p_nr TEXT, p_fall TEXT, p_erwartet TEXT, p_tatsaechlich TEXT)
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
$q$, '23505', '%uq_vehicle_plate%');

-- NULL ist bei plate erlaubt und zählt für UNIQUE nicht als gleicher Wert
SELECT pg_temp.erwarte_ok('V02', 'Drittes ausgemustertes Fahrzeug ohne Kennzeichen ist erlaubt', $q$
    INSERT INTO vehicle (plate, status, current_km, next_service_km, station_id, category_id)
    VALUES (NULL, 'retired', 99000, 99000, 2, 1)
$q$, $q$ SELECT count(*) = 3 FROM vehicle WHERE plate IS NULL $q$);

SELECT pg_temp.erwarte_fehler('V03', 'Ausgemustertes Fahrzeug mit Kennzeichen', $q$
    UPDATE vehicle SET status = 'retired' WHERE vehicle_id = 30
$q$, '23514', '%chk_vehicle_plate_retired%');

SELECT pg_temp.erwarte_fehler('V04', 'E-Mail mit Grossbuchstaben wird abgewiesen', $q$
    INSERT INTO member (email, first_name, last_name, licence_valid_until)
    VALUES ('Anna.Meier@example.ch', 'Anna', 'Meier', '2031-04-30')
$q$, '23514', '%chk_member_email_lower%');

-- Doppelbuchungen (Design Log P3): Fahrzeug 13 ist am 05.12. von 10 bis
-- 14 Uhr (Buchung 101) und von 14 bis 16 Uhr (Buchung 102) gebucht
SELECT pg_temp.erwarte_fehler('V05', 'Überlappende Buchung 13-15 Uhr auf Fahrzeug 13', $q$
    INSERT INTO booking (start_time, end_time, member_id, vehicle_id)
    VALUES ('2026-12-05 13:00', '2026-12-05 15:00', 2, 13)
$q$, '23P01', '%excl_booking_overlap%');

SELECT pg_temp.erwarte_ok('V06', 'Direkt angrenzende Buchung 8-10 Uhr vor Buchung 101', $q$
    INSERT INTO booking (start_time, end_time, member_id, vehicle_id)
    VALUES ('2026-12-05 08:00', '2026-12-05 10:00', 2, 13)
$q$);

SELECT pg_temp.erwarte_ok('V07', 'Stornierte Buchung darf überlappen', $q$
    INSERT INTO booking (start_time, end_time, status, member_id, vehicle_id)
    VALUES ('2026-12-05 11:00', '2026-12-05 13:00', 'cancelled', 2, 13)
$q$);

SELECT pg_temp.erwarte_fehler('V08', 'Zweiter Trip zur selben Buchung 103', $q$
    INSERT INTO trip (booking_id, actual_start, actual_end, km_start, km_end, cost)
    VALUES (103, '2026-09-05 14:00', '2026-09-05 15:00', 44447, 44460, 10.00)
$q$, '23505', '%pk_trip%');

-- ON DELETE RESTRICT meldet ab PostgreSQL 18 den SQLSTATE 23001
-- (restrict_violation), in früheren Versionen 23503. Beides ist korrekt.
SELECT pg_temp.erwarte_fehler('V09', 'Fahrzeug mit Buchungen löschen (RESTRICT)', $q$
    DELETE FROM vehicle WHERE vehicle_id = 10
$q$, '23001,23503', '%fk_booking_vehicle%');


-- =====================================================================
-- Teil B: Trigger
-- =====================================================================

-- Regel 1: Member-Berechtigung
SELECT pg_temp.erwarte_fehler('V10', 'Gesperrter Member (Hans) bucht', $q$
    INSERT INTO booking (start_time, end_time, member_id, vehicle_id)
    VALUES ('2026-12-20 10:00', '2026-12-20 12:00', 8, 11)
$q$, 'P0001', '%Member 8 ist gesperrt%');

SELECT pg_temp.erwarte_ok('V11', 'Carla bucht am letzten Gültigkeitstag ihres Ausweises (08.12.)', $q$
    INSERT INTO booking (start_time, end_time, member_id, vehicle_id)
    VALUES ('2026-12-08 09:00', '2026-12-08 11:00', 3, 11)
$q$);

SELECT pg_temp.erwarte_fehler('V12', 'Carla bucht einen Tag nach Ablauf (09.12.)', $q$
    INSERT INTO booking (start_time, end_time, member_id, vehicle_id)
    VALUES ('2026-12-09 09:00', '2026-12-09 11:00', 3, 11)
$q$, 'P0001', '%Führerausweis von Member 3%');

-- Regel 2: Merkmale
SELECT pg_temp.erwarte_fehler('V13', 'Neue Buchung mit Kindersitz auf Fahrzeug 14 ohne Kindersitz', $q$
    WITH nb AS (
        INSERT INTO booking (start_time, end_time, member_id, vehicle_id)
        VALUES ('2026-12-20 10:00', '2026-12-20 12:00', 2, 14)
        RETURNING booking_id
    )
    INSERT INTO booking_feature (booking_id, feature_id)
    SELECT booking_id, 1 FROM nb
$q$, 'P0001', '%fehlt: Kindersitz%');

SELECT pg_temp.erwarte_fehler('V14', 'Kindersitz von Fahrzeug 13 entfernen (Buchungen 101, 139 brauchen ihn)', $q$
    DELETE FROM vehicle_feature WHERE vehicle_id = 13 AND feature_id = 1
$q$, 'P0001', '%Buchungen: 101, 139%');

-- Regel 3: Umbuchungen. Für die Tests wird ein schwerer Schaden
-- an Fahrzeug 13 gemeldet, Buchung 102 (Fahrzeug 13) soll umgebucht werden.
SELECT pg_temp.erwarte_fehler('V15', 'Ersatzfahrzeug mit anderer Kategorie (Kleinwagen 11)', $q$
    INSERT INTO damage_report (reported_at, severity, description, vehicle_id, member_id)
    VALUES ('2026-12-01 09:00', 'severe', 'Test', 13, 2);
    INSERT INTO reassignment (reassigned_at, report_id, booking_id, new_vehicle_id)
    VALUES ('2026-12-01 09:10', (SELECT max(report_id) FROM damage_report), 102, 11);
$q$, 'P0001', '%andere Kategorie%');

-- Buchung 102 fordert Winterreifen an, Fahrzeug 14 hat sie: auch der
-- Merkmal-Trigger beim anschliessenden Fahrzeugwechsel ist erfüllt
SELECT pg_temp.erwarte_ok('V16', 'Korrekte Umbuchung auf Kombi 14 an derselben Station', $q$
    INSERT INTO damage_report (reported_at, severity, description, vehicle_id, member_id)
    VALUES ('2026-12-01 09:00', 'severe', 'Test', 13, 2);
    INSERT INTO reassignment (reassigned_at, report_id, booking_id, new_vehicle_id)
    VALUES ('2026-12-01 09:10', (SELECT max(report_id) FROM damage_report), 102, 14);
    UPDATE booking SET vehicle_id = 14 WHERE booking_id = 102;
$q$, $q$ SELECT vehicle_id = 14 FROM booking WHERE booking_id = 102 $q$);

-- Regel 4: Schäden und Umbuchungen bleiben unverändert
SELECT pg_temp.erwarte_fehler('V17', 'Schadensmeldung löschen', $q$
    DELETE FROM damage_report WHERE report_id = 1
$q$, 'P0001', '%DELETE auf damage_report%');

-- Umbuchung 4 ist noch nicht benachrichtigt. Wird zusammen mit
-- member_notified noch eine andere Spalte geändert, muss es abgewiesen werden.
SELECT pg_temp.erwarte_fehler('V18', 'Umbuchung 4: member_notified setzen und dabei Ersatzfahrzeug ändern', $q$
    UPDATE reassignment SET member_notified = true, new_vehicle_id = 13 WHERE reassignment_id = 4
$q$, 'P0001', '%UPDATE auf reassignment%');

SELECT pg_temp.erwarte_ok('V19', 'Karin wurde benachrichtigt: member_notified von false auf true', $q$
    UPDATE reassignment SET member_notified = true WHERE reassignment_id = 4
$q$, $q$ SELECT member_notified FROM reassignment WHERE reassignment_id = 4 $q$);


-- =====================================================================
-- Teil C: Ergebnisse der Abfragen aus 03 (Views und Funktionen)
-- =====================================================================

-- Lichtensteig zusätzlich, weil dort Fahrzeug 32 ausser Betrieb ist
SELECT pg_temp.vergleiche('V20', 'Q1: Fahrzeuge in Betrieb in Wattwil (24 retired) und Lichtensteig (32 ausser Betrieb)',
    'Wattwil 20,21,22,23 | Lichtensteig 30,31',
    (SELECT 'Wattwil ' || string_agg(vehicle_id::text, ',' ORDER BY category_id, plate) FILTER (WHERE station_id = 2)
            || ' | Lichtensteig ' || string_agg(vehicle_id::text, ',' ORDER BY category_id, plate) FILTER (WHERE station_id = 3)
     FROM vehicles_in_service));

SELECT pg_temp.vergleiche('V21', 'Q2: Buchungen von Anna, nach Beginn sortiert, offene Fahrt ohne Kosten',
    '103 (61.00), 129 (315.50), 118 (238.00), 101 (offen)',
    (SELECT string_agg(booking_id || ' (' || coalesce(cost::text, 'offen') || ')', ', ' ORDER BY start_time)
     FROM booking_overview
     WHERE email = 'anna.meier@example.ch'));

-- Q3 mit verschiedenen Suchparametern
SELECT pg_temp.vergleiche('V22', 'Q3 leeres Ergebnis: St. Gallen, Kombi, 05.12. 11-15 Uhr',
    '(leer)',
    (SELECT string_agg(vehicle_id::text, ',' ORDER BY vehicle_id)
     FROM find_free_vehicles(1, 'Kombi', '2026-12-05 11:00', '2026-12-05 15:00', ARRAY['Kindersitz', 'Winterreifen'])));

SELECT pg_temp.vergleiche('V23', 'Q3 genau ein Treffer: Wattwil, Kombi mit Kindersitz, 06.12. 8-12 Uhr',
    '22',
    (SELECT string_agg(vehicle_id::text, ',' ORDER BY vehicle_id)
     FROM find_free_vehicles(2, 'Kombi', '2026-12-06 08:00', '2026-12-06 12:00', ARRAY['Kindersitz'])));

SELECT pg_temp.vergleiche('V24', 'Q3 mehrere Treffer: Wattwil, Kombi mit Kindersitz, 08.12. 10-14 Uhr',
    '21,22',
    (SELECT string_agg(vehicle_id::text, ',' ORDER BY vehicle_id)
     FROM find_free_vehicles(2, 'Kombi', '2026-12-08 10:00', '2026-12-08 14:00', ARRAY['Kindersitz'])));

SELECT pg_temp.vergleiche('V25', 'Q4: neue Buchung von Daniel auf Fahrzeug 13 mit Kindersitz und Winterreifen',
    'Kindersitz, Winterreifen',
    (SELECT string_agg(f.name, ', ' ORDER BY f.name)
     FROM booking b
     JOIN booking_feature bf ON bf.booking_id = b.booking_id
     JOIN feature f ON f.feature_id = bf.feature_id
     WHERE b.member_id = 4 AND b.vehicle_id = 13 AND b.start_time = TIMESTAMPTZ '2026-12-05 16:00'));

SELECT pg_temp.vergleiche('V26', 'Q5: Buchung 116 ist storniert',
    'cancelled',
    (SELECT status FROM booking WHERE booking_id = 116));

SELECT pg_temp.vergleiche('V27', 'Q6: Trip 124 abgerechnet, Fahrzeug 20 nachgeführt, Buchung abgeschlossen',
    '55.67 / 9046 / completed',
    (SELECT t.cost || ' / ' || v.current_km || ' / ' || b.status
     FROM trip t
     JOIN booking b ON b.booking_id = t.booking_id
     JOIN vehicle v ON v.vehicle_id = b.vehicle_id
     WHERE t.booking_id = 124));

SELECT pg_temp.vergleiche('V28', 'Q7: Auslastung Fahrzeug 14, ohne die stornierte Buchung 116',
    '2026-09-01: 12.0 h (1.7 %), 2026-10-01: 14.0 h (1.9 %)',
    (SELECT string_agg(monat || ': ' || gebuchte_stunden || ' h (' || auslastung_prozent || ' %)', ', ' ORDER BY monat)
     FROM monthly_utilization
     WHERE vehicle_id = 14));

-- Erwartungswert von Hand aus den Testdaten: St. Gallen, Kombi hat die
-- Fahrten 109 (91.13), 110 (133.17), 112 (301.00), 114 (274.00) und
-- 115 (243.00), zusammen 1042.30. Beispiel 109: 3.83 h * 10.00 + 88 km * 0.60
SELECT pg_temp.vergleiche('V29', 'Q8: Gruppen und Umsatz St. Gallen / Kombi',
    '8 Gruppen, St. Gallen Bahnhof / Kombi: 5 Fahrten, 1042.30',
    (SELECT count(*) || ' Gruppen, ' || string_agg(
                CASE WHEN station = 'St. Gallen Bahnhof' AND kategorie = 'Kombi'
                     THEN station || ' / ' || kategorie || ': ' || fahrten || ' Fahrten, ' || umsatz END, '')
     FROM revenue_by_station_category));

SELECT pg_temp.vergleiche('V30', 'Q9: Umsatz pro Kategorie im November, auch ohne Fahrten',
    'Kombi 4 665.70 | Transporter 2 370.45 | Kleinwagen 4 192.50 | Elektro-Kleinwagen 0 0',
    (SELECT string_agg(kategorie || ' ' || fahrten || ' ' || umsatz, ' | ' ORDER BY umsatz DESC, kategorie)
     FROM revenue_by_category('2026-11-01', '2026-12-01')));

SELECT pg_temp.vergleiche('V31', 'Q10: Servicefällige Fahrzeuge, Grenze 1000 km inklusive, ohne retired',
    '13,32,10,15,21,23',
    (SELECT string_agg(vehicle_id::text, ',' ORDER BY km_bis_service, vehicle_id)
     FROM service_due));

SELECT pg_temp.vergleiche('V32', 'Q11: Schwere Schäden pro 1000 km je Kategorie',
    'Kombi 2051/3/1.463 | Kleinwagen 862/1/1.160 | Transporter 844/0/0.000 | Elektro-Kleinwagen 0/0/-',
    (SELECT string_agg(kategorie || ' ' || km || '/' || schwere || '/' || coalesce(schwere_pro_1000_km::text, '-'), ' | '
                       ORDER BY schwere_pro_1000_km DESC NULLS LAST)
     FROM severe_damage_rate));

SELECT pg_temp.vergleiche('V33', 'Q12: Top 3 nach Umsatz je Kategorie mit Anteil in Prozent',
    'Kleinwagen: 10 (34.3), 11 (24.6), 20 (19.9) | Kombi: 14 (24.4), 22 (21.9), 21 (21.4) | Transporter: 15 (56.2), 23 (43.8)',
    (SELECT string_agg(kategorie || ': ' || fahrzeuge, ' | ' ORDER BY kategorie)
     FROM (
        SELECT kategorie,
               string_agg(vehicle_id || ' (' || anteil_prozent || ')', ', ' ORDER BY rang, vehicle_id) AS fahrzeuge
        FROM vehicle_revenue_ranking
        WHERE rang <= 3
        GROUP BY kategorie) x));

SELECT pg_temp.vergleiche('V34', 'Q13: Offene Benachrichtigungen und Verlauf von Buchung 131',
    'offen: 111 (storniert) | 131: 22 -> 21, 21 -> 22',
    (SELECT 'offen: ' || (SELECT string_agg(booking_id || ' (' || ergebnis || ')', ', ')
                          FROM reassignment_log WHERE NOT member_notified)
            || ' | 131: ' || (SELECT string_agg(old_vehicle_id || ' -> ' || new_vehicle_id, ', ' ORDER BY reassigned_at)
                              FROM reassignment_log WHERE booking_id = 131)));

SELECT pg_temp.vergleiche('V35', 'Q14a: Member ohne Buchung',
    '10',
    (SELECT string_agg(member_id::text, ',' ORDER BY member_id)
     FROM members_without_booking));

SELECT pg_temp.vergleiche('V36', 'Q14b: Fahrzeuge in Betrieb ohne Fahrt (Beginn) im November',
    '14,21,32',
    (SELECT string_agg(vehicle_id::text, ',' ORDER BY vehicle_id)
     FROM vehicles_without_trip('2026-11-01', '2026-12-01')));


-- =====================================================================
-- Teil D: Plausible, aber falsche Formulierungen im Vergleich
-- Die falsche Variante steht absichtlich als eigenes SQL im Test, die
-- richtige kommt, wo möglich, aus den Views und Funktionen von 03.
-- =====================================================================

-- Duplikate im Ergebnis: "Wer hat schon einen Kombi gebucht?" liefert ohne
-- DISTINCT eine Zeile pro Buchung und nicht pro Person
SELECT pg_temp.vergleiche('V37', 'Kombi-Bucher: Zeilen ohne DISTINCT / Personen mit DISTINCT',
    '20 / 9',
    (SELECT count(*) || ' / ' || count(DISTINCT b.member_id)
     FROM booking b
     JOIN vehicle v ON v.vehicle_id = b.vehicle_id
     WHERE v.category_id = 2));

-- Join-Vervielfachung: Werden Trips und Schadensmeldungen in einer
-- Query zusammen gejoint, erscheint jeder Trip einmal pro Meldung seines
-- Fahrzeugs und jede Meldung einmal pro Trip. Q11 aggregiert deshalb
-- zuerst getrennt in zwei CTEs.
SELECT pg_temp.vergleiche('V38', 'Kombi: km und schwere Schäden, Q11 (richtig) gegen naiven Join (falsch)',
    'Q11 2051 km / 3 schwere, naiv 2521 km / 7 schwere',
    (SELECT 'Q11 ' || q.km || ' km / ' || q.schwere || ' schwere, naiv '
            || n.km || ' km / ' || n.schwere || ' schwere'
     FROM severe_damage_rate q,
        (SELECT sum(t.km_end - t.km_start) AS km,
                sum(CASE WHEN d.severity = 'severe' THEN 1 ELSE 0 END) AS schwere
         FROM trip t
         JOIN booking b ON b.booking_id = t.booking_id
         JOIN vehicle v ON v.vehicle_id = b.vehicle_id
         LEFT JOIN damage_report d ON d.vehicle_id = v.vehicle_id
         WHERE v.category_id = 2 AND b.status = 'completed') n
     WHERE q.kategorie = 'Kombi'));

-- NOT IN mit NULL in der Unterabfrage: "Welche Fahrzeuge waren noch nie
-- Ersatzfahrzeug?" new_vehicle_id ist bei Stornierungen NULL.
-- x NOT IN (13, 21, 22, NULL) ist für kein x TRUE, sondern UNKNOWN,
-- deshalb liefert NOT IN gar keine Zeilen.
SELECT pg_temp.vergleiche('V39', 'Nie Ersatzfahrzeug: NOT IN (falsch) / NOT EXISTS (richtig)',
    '0 / 12',
    (SELECT (SELECT count(*) FROM vehicle v
             WHERE v.vehicle_id NOT IN (SELECT r.new_vehicle_id FROM reassignment r))
            || ' / ' ||
            (SELECT count(*) FROM vehicle v
             WHERE NOT EXISTS (SELECT 1 FROM reassignment r WHERE r.new_vehicle_id = v.vehicle_id))));

-- Zeitfilter im WHERE statt in der ON-Bedingung macht den LEFT JOIN von
-- Q9 zu einem INNER JOIN, die Kategorie ohne Fahrten verschwindet
-- (NULL >= Datum ist UNKNOWN)
SELECT pg_temp.vergleiche('V40', 'November-Umsatz: Zeilen in Q9 (Filter in ON) / mit Filter in WHERE',
    '4 / 3',
    (SELECT
        (SELECT count(*) FROM revenue_by_category('2026-11-01', '2026-12-01'))
        || ' / ' ||
        (SELECT count(*) FROM (
            SELECT c.category_id
            FROM category c
            LEFT JOIN vehicle v ON v.category_id = c.category_id
            LEFT JOIN booking b ON b.vehicle_id = v.vehicle_id
            LEFT JOIN trip t ON t.booking_id = b.booking_id
            WHERE b.status = 'completed'
              AND t.actual_start >= TIMESTAMPTZ '2026-11-01'
              AND t.actual_start <  TIMESTAMPTZ '2026-12-01'
            GROUP BY c.category_id) y)));

-- IN statt relationaler Division. Gesucht sind Kombis in St. Gallen mit
-- Anhängerkupplung UND Veloträger (wie Buchung 111). IN liefert jedes
-- Fahrzeug mit mindestens einem der Merkmale. Ohne Zeitfenster und
-- Status, deshalb hier mit eigenem SQL statt find_free_vehicles.
SELECT pg_temp.vergleiche('V41', 'Anhängerkupplung und Veloträger: IN (falsch) / Division (richtig)',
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

-- Überschneidung mit BETWEEN. Ist Fahrzeug 13 am 05.12. von 8 bis 10 Uhr
-- frei? BETWEEN schliesst die Grenzen ein, Buchung 101 beginnt um 10:00
-- und gilt fälschlich als Konflikt. Richtig ist der halboffene Vergleich
-- wie in Q3 und im EXCLUDE-Constraint.
SELECT pg_temp.vergleiche('V42', 'Fahrzeug 13, 05.12. 8-10 Uhr: BETWEEN (falsch) / Q3 (richtig)',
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
            SELECT 1 FROM find_free_vehicles(1, 'Kombi', '2026-12-05 08:00', '2026-12-05 10:00', ARRAY[]::text[])
            WHERE vehicle_id = 13)
             THEN 'frei' ELSE 'belegt' END));


-- =====================================================================
-- Teil E: Bewusste Grenzen des Schemas (Counterexamples)
-- "ok" heisst hier: die Grenze verhält sich so, wie wir sie beschreiben.
-- Diese Fälle schützt die Datenbank NICHT.
-- =====================================================================

-- G1: Der Status des Fahrzeugs wird beim Buchen nicht geprüft. Q3 bietet
-- solche Fahrzeuge nicht an, ein direktes INSERT wird aber angenommen.
SELECT pg_temp.erwarte_ok('G1', 'Grenze: Buchung auf Fahrzeug 32 (ausser Betrieb) wird angenommen', $q$
    INSERT INTO booking (start_time, end_time, member_id, vehicle_id)
    VALUES ('2026-12-20 10:00', '2026-12-20 12:00', 2, 32)
$q$);

-- G2: Trip und Buchung werden nicht gegeneinander geprüft: weder der
-- Status der Buchung noch, ob km_start zum Kilometerstand des Fahrzeugs
-- passt. Das stellt der Ablauf in Q6 sicher, nicht das Schema. Die
-- Umsatz-Abfragen zählen nur abgeschlossene Buchungen, ein solcher Trip
-- verfälscht den Umsatz deshalb nicht.
SELECT pg_temp.erwarte_ok('G2', 'Grenze: Trip zur stornierten Buchung 127 wird angenommen, zählt nicht als Umsatz', $q$
    INSERT INTO trip (booking_id, actual_start, actual_end, km_start, km_end, cost)
    VALUES (127, '2026-11-22 10:00', '2026-11-22 14:00', 54200, 54250, 70.00)
$q$, $q$ SELECT sum(fahrten) = 28 FROM revenue_by_station_category $q$);

-- G3: Umbuchung und Buchung werden nicht gegeneinander geprüft. Die
-- Umbuchung wird protokolliert, die Buchung bleibt aber auf dem alten
-- Fahrzeug (bzw. bei NULL bestätigt), wenn das UPDATE danach fehlt. Ein
-- einfacher Vergleich booking.vehicle_id = new_vehicle_id ginge nicht,
-- weil eine Buchung mehrfach umgebucht werden kann (Buchung 131). Auch
-- dass das beschädigte Fahrzeug auf out_of_service gesetzt wird, prüft
-- das Schema nicht. Alles zusammen gehört in eine Transaktion (P5).
SELECT pg_temp.erwarte_ok('G3', 'Grenze: Umbuchung auf 14 protokolliert, Buchung 102 bleibt auf 13', $q$
    INSERT INTO damage_report (reported_at, severity, description, vehicle_id, member_id)
    VALUES ('2026-12-01 09:00', 'severe', 'Test', 13, 2);
    INSERT INTO reassignment (reassigned_at, report_id, booking_id, new_vehicle_id)
    VALUES ('2026-12-01 09:10', (SELECT max(report_id) FROM damage_report), 102, 14);
$q$, $q$ SELECT vehicle_id = 13 FROM booking WHERE booking_id = 102 $q$);

-- G4: Q7 ordnet Buchung 115 ganz dem Oktober zu, tatsächlich liegen
-- 4 Stunden im Oktober und 10 im November. Fahrzeug 14 hat im Oktober
-- nur diese eine Buchung, im November keine weitere.
SELECT pg_temp.vergleiche('G4', 'Grenze: Fahrzeug 14 in Q7 (Okt / Nov) gegen tatsächliche Aufteilung von Buchung 115',
    'Q7 14.0 / 0, tatsächlich 4 / 10',
    (SELECT 'Q7 '
            || coalesce((SELECT gebuchte_stunden::text FROM monthly_utilization
                         WHERE vehicle_id = 14 AND monat = DATE '2026-10-01'), '0') || ' / '
            || coalesce((SELECT gebuchte_stunden::text FROM monthly_utilization
                         WHERE vehicle_id = 14 AND monat = DATE '2026-11-01'), '0')
            || ', tatsächlich '
            || round(extract(epoch FROM TIMESTAMPTZ '2026-11-01' - start_time) / 3600) || ' / '
            || round(extract(epoch FROM end_time - TIMESTAMPTZ '2026-11-01') / 3600)
     FROM booking
     WHERE booking_id = 115));

-- G5: cost wird gespeichert und vom Schema nicht gegen die Tarife geprüft
-- (gewollt, Design Log P3). Ein falscher Betrag wird angenommen.
SELECT pg_temp.erwarte_ok('G5', 'Grenze: Trip mit falschem Betrag (1.00 statt rund 115) wird angenommen', $q$
    INSERT INTO trip (booking_id, actual_start, actual_end, km_start, km_end, cost)
    VALUES (120, '2026-12-02 07:00', '2026-12-02 12:00', 89500, 89550, 1.00)
$q$, $q$ SELECT cost = 1.00 FROM trip WHERE booking_id = 120 $q$);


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

-- Kontrolle: bricht mit einem Fehler ab, wenn ein Test fehlschlägt oder
-- nicht gelaufen ist (z. B. weil 03 vorher nicht ausgeführt wurde).
-- Mit psql -v ON_ERROR_STOP=1 endet der Lauf dann mit Exit-Code 3.
DO $$
DECLARE
    v_total  INTEGER;
    v_failed INTEGER;
BEGIN
    SELECT count(*), count(*) FILTER (WHERE NOT bestanden) INTO v_total, v_failed FROM testlauf;
    IF v_total <> 47 OR v_failed > 0 THEN
        RAISE EXCEPTION 'Validierung fehlgeschlagen: % von 47 Tests gelaufen, davon % fehlgeschlagen',
            v_total, v_failed;
    END IF;
END;
$$;
