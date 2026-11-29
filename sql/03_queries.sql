-- =====================================================================
-- Carsharing-Datenbank: zentrale Abfragen und Änderungen
--
-- Die 14 Beispiele folgen einem Tag in der Zentrale der Genossenschaft
-- am Stichtag 01.12.2026. Jedes Beispiel nennt die fachliche Frage, den
-- Bezug zu P1 (UC = Use Case, FF = fachliche Frage) und das erwartete
-- Ergebnis mit den Testdaten aus 02_test_data.sql.
--
-- Die lesenden Abfragen sind als View oder (bei Suchparametern) als
-- SQL-Funktion angelegt und werden direkt danach aufgerufen. So prüft
-- 04_validation.sql genau diese Abfragen und nicht eine Kopie davon.
--
-- Achtung: Q4 bis Q6 ändern Daten. Das Skript ist deshalb für einen
-- Durchlauf nach 01 und 02 gedacht. Für einen neuen Durchlauf zuerst
-- wieder 01_schema.sql und 02_test_data.sql ausführen.
-- Die Erwartungswerte ab Q7 enthalten bereits den Trip aus Q6.
-- =====================================================================

SET client_encoding = 'UTF8';
SET TIME ZONE 'Europe/Zurich';
SET search_path TO carsharing, public;


-- ---------------------------------------------------------------------
-- Q1 | Fahrzeuge in Betrieb an einer Station (Flottenteam)
-- Frage:     Welche Fahrzeuge der Station Wattwil sind in Betrieb, also
--            weder ausser Betrieb noch ausgemustert? Ob ein Fahrzeug in
--            einem bestimmten Zeitfenster frei ist, beantwortet erst Q3.
-- Technik:   einfacher Filter und Sortierung
-- Erwartet:  Fahrzeuge 20, 21, 22, 23; das ausgemusterte Fahrzeug 24 fehlt.
--            Fahrzeug 20 erscheint, obwohl es am Stichtag 8-12 Uhr gebucht ist.
-- ---------------------------------------------------------------------
CREATE OR REPLACE VIEW vehicles_in_service AS
SELECT vehicle_id, plate, station_id, category_id, current_km
FROM vehicle
WHERE status = 'available';

SELECT vehicle_id, plate, category_id, current_km
FROM vehicles_in_service
WHERE station_id = 2
ORDER BY category_id, plate;


-- ---------------------------------------------------------------------
-- Q2 | Buchungsübersicht eines Members (Member, FA aus P1)
-- Frage:     Welche Buchungen hat Anna Meier, mit welchem Fahrzeug, an
--            welcher Station und was haben ihre Fahrten gekostet?
-- Technik:   Join über sechs Tabellen, LEFT JOIN für Buchungen ohne Fahrt
-- Erwartet:  4 Buchungen (103, 129, 118, 101), bei 101 ist die Fahrt
--            noch offen (cost NULL) und das Fahrzeug bereits das
--            Ersatzfahrzeug 13
-- ---------------------------------------------------------------------
CREATE OR REPLACE VIEW booking_overview AS
SELECT b.booking_id,
       b.start_time,
       b.end_time,
       b.status,
       m.member_id,
       m.email,
       v.vehicle_id,
       v.plate,
       c.name  AS kategorie,
       s.name  AS station,
       t.cost
FROM member m
JOIN booking  b ON b.member_id   = m.member_id
JOIN vehicle  v ON v.vehicle_id  = b.vehicle_id
JOIN category c ON c.category_id = v.category_id
JOIN station  s ON s.station_id  = v.station_id
LEFT JOIN trip t ON t.booking_id = b.booking_id;

SELECT booking_id, start_time, end_time, status, plate, kategorie, station, cost
FROM booking_overview
WHERE email = 'anna.meier@example.ch'
ORDER BY start_time;


-- ---------------------------------------------------------------------
-- Q3 | Freie Fahrzeuge suchen (UC1, FF1)
-- Frage:     Welche Kombis an der Station St. Gallen sind am 05.12.2026
--            von 16 bis 18 Uhr frei und haben Kindersitz und Winterreifen?
-- Technik:   SQL-Funktion mit Suchparametern, CTE für die gewünschten
--            Merkmale, NOT EXISTS für "keine überlappende Buchung",
--            relationale Division mit doppeltem NOT EXISTS für "besitzt
--            alle gewünschten Merkmale" ("es gibt kein gewünschtes
--            Merkmal, das dem Fahrzeug fehlt"). Ein unbekannter
--            Merkmalsname zählt als Merkmal, das kein Fahrzeug hat.
-- Erwartet:  genau Fahrzeug 13. Fahrzeug 12 ist ausser Betrieb, 14 hat
--            keinen Kindersitz. Die Buchung 102 auf Fahrzeug 13 endet
--            um 16 Uhr und gilt nicht als Überschneidung.
-- ---------------------------------------------------------------------
CREATE OR REPLACE FUNCTION find_free_vehicles(
    p_station_id  BIGINT,
    p_category    TEXT,
    p_start       TIMESTAMPTZ,
    p_end         TIMESTAMPTZ,
    p_features    TEXT[]
)
RETURNS TABLE (vehicle_id BIGINT, plate VARCHAR, kategorie VARCHAR, station VARCHAR)
LANGUAGE sql STABLE AS $$
    WITH wanted_features AS (
        SELECT f.feature_id
        FROM unnest(p_features) AS w(name)
        LEFT JOIN feature f ON f.name = w.name
    )
    SELECT v.vehicle_id, v.plate, c.name, s.name
    FROM vehicle v
    JOIN category c ON c.category_id = v.category_id
    JOIN station  s ON s.station_id  = v.station_id
    WHERE v.station_id = p_station_id
      AND c.name = p_category
      AND v.status = 'available'
      -- keine nicht stornierte Buchung, die das Zeitfenster überlappt
      AND NOT EXISTS (
          SELECT 1
          FROM booking b
          WHERE b.vehicle_id = v.vehicle_id
            AND b.status <> 'cancelled'
            AND b.start_time < p_end
            AND b.end_time   > p_start
      )
      -- kein gewünschtes Merkmal, das dem Fahrzeug fehlt
      AND NOT EXISTS (
          SELECT 1
          FROM wanted_features wf
          WHERE NOT EXISTS (
              SELECT 1
              FROM vehicle_feature vf
              WHERE vf.vehicle_id = v.vehicle_id
                AND vf.feature_id = wf.feature_id
          )
      )
    ORDER BY v.vehicle_id;
$$;

SELECT *
FROM find_free_vehicles(1, 'Kombi',
                        '2026-12-05 16:00', '2026-12-05 18:00',
                        ARRAY['Kindersitz', 'Winterreifen']);


-- ---------------------------------------------------------------------
-- Q4 | Buchung anlegen (UC1) - Datenänderung 1
-- Daniel Frei bucht das in Q3 gefundene Fahrzeug 13 mit Kindersitz und
-- Winterreifen. Buchung und angeforderte Merkmale werden in einer
-- Anweisung angelegt (INSERT im WITH-Teil, RETURNING liefert die neue ID).
-- Geprüft wird durch die Datenbank selbst: EXCLUDE-Constraint gegen
-- Doppelbuchungen, Trigger für Member-Berechtigung und Merkmale.
-- Erwartet:  neue Buchung 139 mit den Merkmalen 1 und 4; Q3 findet für
--            dasselbe Zeitfenster danach kein Fahrzeug mehr
-- ---------------------------------------------------------------------
WITH new_booking AS (
    INSERT INTO booking (start_time, end_time, member_id, vehicle_id)
    VALUES ('2026-12-05 16:00', '2026-12-05 18:00', 4, 13)
    RETURNING booking_id
)
INSERT INTO booking_feature (booking_id, feature_id)
SELECT nb.booking_id, f.feature_id
FROM new_booking nb
JOIN feature f ON f.name IN ('Kindersitz', 'Winterreifen')
RETURNING booking_id, feature_id;


-- ---------------------------------------------------------------------
-- Q5 | Buchung stornieren (UC1) - Datenänderung 2
-- Luca Berger storniert seine Buchung 116 vom 03.12. Die Zeile bleibt
-- erhalten (Nachvollziehbarkeit), fällt aber aus dem EXCLUDE-Constraint
-- heraus, das Zeitfenster ist für Fahrzeug 14 also wieder frei.
-- Erwartet:  1 Zeile, Status cancelled
-- ---------------------------------------------------------------------
UPDATE booking
SET status = 'cancelled'
WHERE booking_id = 116
  AND status = 'confirmed'
RETURNING booking_id, vehicle_id, start_time, status;


-- ---------------------------------------------------------------------
-- Q6 | Fahrt abschliessen und abrechnen (UC3) - Datenänderung 3
-- Fabian Graf bringt Fahrzeug 20 (Buchung 124) um 12:10 mit 9046 km
-- zurück. Trip anlegen, Kosten aus den aktuellen Tarifen berechnen,
-- Kilometerstand des Fahrzeugs nachführen und Buchung abschliessen.
-- Die drei Schritte gehören zusammen und laufen deshalb als Transaktion
-- (genauer betrachtet in P5). Jeder Schritt wirkt nur, wenn die Buchung
-- noch bestätigt ist bzw. der Trip angelegt wurde.
-- Erwartet:  cost = 4.0833 h * 8.00 + 46 km * 0.50 = 55.67,
--            Fahrzeug 20 danach auf 9046 km, Buchung 124 completed
-- ---------------------------------------------------------------------
BEGIN;

WITH rueckgabe (booking_id, actual_start, actual_end, km_end) AS (
    VALUES (124, TIMESTAMPTZ '2026-12-01 08:05', TIMESTAMPTZ '2026-12-01 12:10', 9046)
)
INSERT INTO trip (booking_id, actual_start, actual_end, km_start, km_end, cost)
SELECT r.booking_id,
       r.actual_start,
       r.actual_end,
       v.current_km,
       r.km_end,
       round(extract(epoch FROM r.actual_end - r.actual_start) / 3600 * c.hourly_rate
             + (r.km_end - v.current_km) * c.km_rate, 2)
FROM rueckgabe r
JOIN booking  b ON b.booking_id  = r.booking_id AND b.status = 'confirmed'
JOIN vehicle  v ON v.vehicle_id  = b.vehicle_id
JOIN category c ON c.category_id = v.category_id
RETURNING booking_id, km_start, km_end, cost;

UPDATE vehicle v
SET current_km = t.km_end
FROM trip t
JOIN booking b ON b.booking_id = t.booking_id
WHERE t.booking_id = 124
  AND b.status = 'confirmed'
  AND v.vehicle_id = b.vehicle_id;

UPDATE booking
SET status = 'completed'
WHERE booking_id = 124
  AND status = 'confirmed'
  AND EXISTS (SELECT 1 FROM trip WHERE booking_id = 124);

COMMIT;


-- ---------------------------------------------------------------------
-- Q7 | Auslastung pro Fahrzeug und Monat (Stationspartner, FF2)
-- Frage:     Wie viele Stunden war jedes Fahrzeug von September bis
--            November gebucht und wie viel Prozent des Monats ist das?
-- Technik:   View mit CTE, Aggregation und Gruppierung nach Monat
-- Annahmen:  Eine Buchung zählt in den Monat (Schweizer Zeit), in dem sie
--            beginnt. Buchung 115 (31.10. 20 Uhr bis 01.11. 10 Uhr) zählt
--            deshalb mit 14 Stunden ganz zum Oktober (Grenze, siehe G4
--            in 04). Ein Monat hat Tage * 24 Stunden, die Zeitumstellung
--            wird für den Prozentwert nicht berücksichtigt.
-- Erwartet:  Fahrzeug 14 im September 12 h, im Oktober 14 h, im
--            November keine Zeile; stornierte Buchungen zählen nicht
-- ---------------------------------------------------------------------
CREATE OR REPLACE VIEW monthly_utilization AS
WITH booked AS (
    SELECT b.vehicle_id,
           date_trunc('month', b.start_time AT TIME ZONE 'Europe/Zurich')::date AS monat,
           extract(epoch FROM b.end_time - b.start_time) / 3600 AS stunden
    FROM booking b
    WHERE b.status <> 'cancelled'
)
SELECT v.vehicle_id,
       v.plate,
       bk.monat,
       count(*)                    AS buchungen,
       round(sum(bk.stunden), 1)   AS gebuchte_stunden,
       round(100 * sum(bk.stunden)
             / (extract(day FROM (bk.monat + INTERVAL '1 month') - bk.monat) * 24), 1) AS auslastung_prozent
FROM booked bk
JOIN vehicle v ON v.vehicle_id = bk.vehicle_id
GROUP BY v.vehicle_id, v.plate, bk.monat;

SELECT *
FROM monthly_utilization
WHERE monat >= DATE '2026-09-01'
  AND monat <  DATE '2026-12-01'
ORDER BY vehicle_id, monat;


-- ---------------------------------------------------------------------
-- Q8 | Umsatz pro Station und Kategorie (Geschäftsstelle, FF3)
-- Frage:     Welcher Umsatz wurde pro Station und Fahrzeugkategorie erzielt?
-- Technik:   View, Join über fünf Tabellen, Aggregation. Nur Fahrten zu
--            abgeschlossenen Buchungen zählen als Umsatz (vgl. G2 in 04).
-- Hinweis:   Die Station ist die aktuelle Heimstation des Fahrzeugs
--            (Counterexample aus P2: Verlegungen werden nicht historisiert).
-- Erwartet:  8 Gruppen (Lichtensteig hat keinen Transporter),
--            St. Gallen / Kombi: 5 Fahrten, 1042.30
-- ---------------------------------------------------------------------
CREATE OR REPLACE VIEW revenue_by_station_category AS
SELECT s.name        AS station,
       c.name        AS kategorie,
       count(*)      AS fahrten,
       sum(t.cost)   AS umsatz
FROM trip t
JOIN booking  b ON b.booking_id  = t.booking_id
JOIN vehicle  v ON v.vehicle_id  = b.vehicle_id
JOIN station  s ON s.station_id  = v.station_id
JOIN category c ON c.category_id = v.category_id
WHERE b.status = 'completed'
GROUP BY s.station_id, s.name, c.category_id, c.name;

SELECT *
FROM revenue_by_station_category
ORDER BY station, umsatz DESC;


-- ---------------------------------------------------------------------
-- Q9 | Umsatz pro Kategorie in einem Zeitraum, auch ohne Umsatz (Geschäftsstelle)
-- Frage:     Wie viel Umsatz brachte jede Kategorie im November, auch
--            wenn es keine Fahrten gab?
-- Technik:   SQL-Funktion mit Zeitraum, LEFT JOIN-Kette ab category,
--            Zeit- und Statusfilter in der ON-Bedingung und nicht im
--            WHERE (sonst verschwindet die Kategorie ohne Fahrten wieder,
--            siehe V40 in 04), COALESCE für 0 statt NULL
-- Erwartet:  4 Zeilen: Kombi 665.70, Transporter 370.45, Kleinwagen
--            192.50, Elektro-Kleinwagen mit 0 Fahrten und Umsatz 0
-- ---------------------------------------------------------------------
CREATE OR REPLACE FUNCTION revenue_by_category(p_from TIMESTAMPTZ, p_to TIMESTAMPTZ)
RETURNS TABLE (kategorie VARCHAR, fahrten BIGINT, umsatz NUMERIC)
LANGUAGE sql STABLE AS $$
    SELECT c.name,
           count(t.booking_id),
           coalesce(sum(t.cost), 0)
    FROM category c
    LEFT JOIN vehicle v ON v.category_id = c.category_id
    LEFT JOIN booking b ON b.vehicle_id  = v.vehicle_id
                       AND b.status = 'completed'
    LEFT JOIN trip    t ON t.booking_id  = b.booking_id
                       AND t.actual_start >= p_from
                       AND t.actual_start <  p_to
    GROUP BY c.category_id, c.name
$$;

SELECT *
FROM revenue_by_category('2026-11-01', '2026-12-01')
ORDER BY umsatz DESC, kategorie;


-- ---------------------------------------------------------------------
-- Q10 | Fahrzeuge kurz vor dem Service (Flottenteam, FF4)
-- Frage:     Welche Fahrzeuge sind höchstens 1000 km vom nächsten
--            Service entfernt oder schon darüber?
-- Technik:   View, berechnete Spalte, Filter, Sortierung
-- Erwartet:  13 (-500), 32 (0), 10 (300), 15 (500), 21 (800), 23 (1000);
--            das ausgemusterte Fahrzeug 24 fehlt, obwohl es "fällig" wäre
-- ---------------------------------------------------------------------
CREATE OR REPLACE VIEW service_due AS
SELECT v.vehicle_id,
       v.plate,
       s.name                               AS station,
       v.status,
       v.current_km,
       v.next_service_km,
       v.next_service_km - v.current_km     AS km_bis_service
FROM vehicle v
JOIN station s ON s.station_id = v.station_id
WHERE v.status <> 'retired'
  AND v.next_service_km - v.current_km <= 1000;

SELECT *
FROM service_due
ORDER BY km_bis_service, vehicle_id;


-- ---------------------------------------------------------------------
-- Q11 | Schwere Schäden pro 1000 km je Kategorie (Flottenteam, FF5)
-- Frage:     Welche Kategorie hat die meisten schweren Schäden pro 1000
--            gefahrene Kilometer?
-- Technik:   View mit zwei CTEs, die je für sich aggregieren (sonst
--            vervielfacht der Join Trips x Meldungen die Kilometer, siehe
--            V38 in 04), bedingte Aggregation mit SUM(CASE ...),
--            NULLIF gegen Division durch 0
-- Erwartet:  Kombi 3 schwere auf 2051 km (1.463), Kleinwagen 1 auf
--            862 km (1.160), Transporter 0 (0.000), Elektro-Kleinwagen
--            ohne Kilometer (NULL, am Schluss)
-- ---------------------------------------------------------------------
CREATE OR REPLACE VIEW severe_damage_rate AS
WITH km_per_category AS (
    SELECT v.category_id,
           sum(t.km_end - t.km_start) AS km
    FROM trip t
    JOIN booking b ON b.booking_id = t.booking_id
    JOIN vehicle v ON v.vehicle_id = b.vehicle_id
    WHERE b.status = 'completed'
    GROUP BY v.category_id
),
damage_per_category AS (
    SELECT v.category_id,
           count(*) AS meldungen,
           sum(CASE WHEN d.severity = 'severe' THEN 1 ELSE 0 END) AS schwere
    FROM damage_report d
    JOIN vehicle v ON v.vehicle_id = d.vehicle_id
    GROUP BY v.category_id
)
SELECT c.name                       AS kategorie,
       coalesce(k.km, 0)            AS km,
       coalesce(d.meldungen, 0)     AS meldungen,
       coalesce(d.schwere, 0)       AS schwere,
       round(1000.0 * coalesce(d.schwere, 0) / NULLIF(k.km, 0), 3) AS schwere_pro_1000_km
FROM category c
LEFT JOIN km_per_category     k ON k.category_id = c.category_id
LEFT JOIN damage_per_category d ON d.category_id = c.category_id;

SELECT *
FROM severe_damage_rate
ORDER BY schwere_pro_1000_km DESC NULLS LAST;


-- ---------------------------------------------------------------------
-- Q12 | Umsatzstärkste Fahrzeuge je Kategorie (Geschäftsstelle)
-- Frage:     Welche drei Fahrzeuge jeder Kategorie bringen am meisten
--            Umsatz und welchen Anteil am Kategorienumsatz haben sie?
-- Technik:   View mit Window Functions: RANK() und SUM() OVER (PARTITION
--            BY ...). Ein Fahrzeug bleibt dabei eine eigene Zeile, anders
--            als bei GROUP BY. RANK statt ROW_NUMBER, damit bei gleichem
--            Umsatz kein Fahrzeug willkürlich wegfällt (dann evtl. mehr als 3).
-- Erwartet:  Kleinwagen 10, 11, 20; Kombi 14, 22, 21; Transporter 15, 23
--            (es gibt nur 2); Elektro-Kleinwagen fehlt (kein Umsatz)
-- ---------------------------------------------------------------------
CREATE OR REPLACE VIEW vehicle_revenue_ranking AS
WITH revenue_per_vehicle AS (
    SELECT v.vehicle_id,
           v.plate,
           v.category_id,
           sum(t.cost) AS umsatz
    FROM trip t
    JOIN booking b ON b.booking_id = t.booking_id
    JOIN vehicle v ON v.vehicle_id = b.vehicle_id
    WHERE b.status = 'completed'
    GROUP BY v.vehicle_id, v.plate, v.category_id
)
SELECT c.name AS kategorie,
       r.vehicle_id,
       r.plate,
       r.umsatz,
       RANK() OVER (PARTITION BY r.category_id ORDER BY r.umsatz DESC) AS rang,
       round(100 * r.umsatz / sum(r.umsatz) OVER (PARTITION BY r.category_id), 1) AS anteil_prozent
FROM revenue_per_vehicle r
JOIN category c ON c.category_id = r.category_id;

SELECT kategorie, rang, vehicle_id, plate, umsatz, anteil_prozent
FROM vehicle_revenue_ranking
WHERE rang <= 3
ORDER BY kategorie, rang, vehicle_id;


-- ---------------------------------------------------------------------
-- Q13 | Umbuchungsprotokoll als View (UC2, Nachvollziehbarkeit)
-- Die View fasst jede Umbuchung mit Member, altem und neuem Fahrzeug
-- zusammen. Das alte Fahrzeug kommt über die Schadensmeldung, weil
-- old_vehicle_id in P3 aus reassignment entfernt wurde. Die Logik muss
-- so nur einmal geschrieben werden.
-- Technik:   VIEW, LEFT JOIN für die Stornierungen (new_vehicle_id NULL),
--            CASE für die Ausgabe
-- ---------------------------------------------------------------------
CREATE OR REPLACE VIEW reassignment_log AS
SELECT r.reassignment_id,
       r.reassigned_at,
       r.booking_id,
       b.start_time,
       m.member_id,
       m.first_name || ' ' || m.last_name   AS member_name,
       m.email,
       d.report_id,
       d.vehicle_id                         AS old_vehicle_id,
       ov.plate                             AS old_plate,
       r.new_vehicle_id,
       nv.plate                             AS new_plate,
       CASE WHEN r.new_vehicle_id IS NULL THEN 'storniert' ELSE 'umgebucht' END AS ergebnis,
       r.member_notified
FROM reassignment r
JOIN damage_report d  ON d.report_id   = r.report_id
JOIN booking       b  ON b.booking_id  = r.booking_id
JOIN member        m  ON m.member_id   = b.member_id
JOIN vehicle       ov ON ov.vehicle_id = d.vehicle_id
LEFT JOIN vehicle  nv ON nv.vehicle_id = r.new_vehicle_id;

-- Q13a: Wer muss noch benachrichtigt werden?
-- Erwartet: genau Karin Lutz, Buchung 111, storniert
SELECT member_name, email, booking_id, start_time, old_plate, new_plate, ergebnis
FROM reassignment_log
WHERE NOT member_notified
ORDER BY reassigned_at;

-- Q13b: Verlauf einer mehrfach umgebuchten Buchung
-- Erwartet: Buchung 131 zuerst von 22 auf 21, danach von 21 zurück auf 22
SELECT reassigned_at, report_id, old_vehicle_id, new_vehicle_id, ergebnis
FROM reassignment_log
WHERE booking_id = 131
ORDER BY reassigned_at;


-- ---------------------------------------------------------------------
-- Q14 | Inaktive Member und ungenutzte Fahrzeuge (Geschäftsstelle, Flottenteam)
-- Technik:   Anti-Join mit NOT EXISTS, Mengenoperation EXCEPT
-- ---------------------------------------------------------------------

-- Q14a: Welche Member haben noch nie gebucht?
-- NOT EXISTS statt NOT IN, weil NOT IN bei NULL in der Unterabfrage kein
-- Ergebnis mehr liefert (siehe V39 in 04).
-- Erwartet: Jonas Ammann
CREATE OR REPLACE VIEW members_without_booking AS
SELECT m.member_id, m.first_name, m.last_name, m.email
FROM member m
WHERE NOT EXISTS (
    SELECT 1
    FROM booking b
    WHERE b.member_id = m.member_id
);

SELECT *
FROM members_without_booking
ORDER BY member_id;

-- Q14b: Welche nicht ausgemusterten Fahrzeuge hatten im November keine
-- Fahrt? Massgebend ist der Beginn der Fahrt.
-- Erwartet: 14 (Fahrt 115 begann am 31.10. und endete erst am 01.11.),
--           21, 32
CREATE OR REPLACE FUNCTION vehicles_without_trip(p_from TIMESTAMPTZ, p_to TIMESTAMPTZ)
RETURNS TABLE (vehicle_id BIGINT, plate VARCHAR)
LANGUAGE sql STABLE AS $$
    SELECT v.vehicle_id, v.plate
    FROM vehicle v
    WHERE v.status <> 'retired'
    EXCEPT
    SELECT v.vehicle_id, v.plate
    FROM trip t
    JOIN booking b ON b.booking_id = t.booking_id
    JOIN vehicle v ON v.vehicle_id = b.vehicle_id
    WHERE t.actual_start >= p_from
      AND t.actual_start <  p_to
$$;

SELECT *
FROM vehicles_without_trip('2026-11-01', '2026-12-01')
ORDER BY vehicle_id;
