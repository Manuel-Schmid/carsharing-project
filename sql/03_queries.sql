-- =====================================================================
-- Carsharing-Datenbank: zentrale Abfragen und Änderungen
--
-- Die 14 Beispiele folgen einem Tag in der Zentrale der Genossenschaft
-- am Stichtag 01.12.2026. Jedes Beispiel nennt die fachliche Frage, den
-- Bezug zu P1 (UC = Use Case, FF = fachliche Frage) und das erwartete
-- Ergebnis mit den Testdaten aus 02_test_data.sql.
--
-- Achtung: Q4 bis Q6 ändern Daten. Das Skript ist deshalb für einen
-- Durchlauf nach 01 und 02 gedacht. Für einen neuen Durchlauf zuerst
-- wieder 01_schema.sql und 02_test_data.sql ausführen.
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
SELECT vehicle_id, plate, category_id, current_km
FROM vehicle
WHERE station_id = 2
  AND status = 'available'
ORDER BY category_id, plate;


-- ---------------------------------------------------------------------
-- Q2 | Buchungsübersicht eines Members (Member, FA aus P1)
-- Frage:     Welche Buchungen hat Anna Meier, mit welchem Fahrzeug, an
--            welcher Station und was haben ihre Fahrten gekostet?
-- Technik:   Join über fünf Tabellen, LEFT JOIN für Buchungen ohne Fahrt
-- Erwartet:  4 Buchungen (103, 129, 118, 101), bei 101 ist die Fahrt
--            noch offen (cost NULL) und das Fahrzeug bereits das
--            Ersatzfahrzeug 13
-- ---------------------------------------------------------------------
SELECT b.booking_id,
       b.start_time,
       b.end_time,
       b.status,
       v.plate,
       c.name  AS kategorie,
       s.name  AS station,
       t.cost
FROM member m
JOIN booking  b ON b.member_id   = m.member_id
JOIN vehicle  v ON v.vehicle_id  = b.vehicle_id
JOIN category c ON c.category_id = v.category_id
JOIN station  s ON s.station_id  = v.station_id
LEFT JOIN trip t ON t.booking_id = b.booking_id
WHERE m.email = 'anna.meier@example.ch'
ORDER BY b.start_time;


-- ---------------------------------------------------------------------
-- Q3 | Freie Fahrzeuge suchen (UC1, FF1)
-- Frage:     Welche Kombis an der Station St. Gallen sind am 05.12.2026
--            von 16 bis 18 Uhr frei und haben Kindersitz und Winterreifen?
-- Technik:   CTE für die Suchparameter, NOT EXISTS für "keine
--            überlappende Buchung", relationale Division mit doppeltem
--            NOT EXISTS für "besitzt alle gewünschten Merkmale"
--            ("es gibt kein gewünschtes Merkmal, das dem Fahrzeug fehlt")
-- Erwartet:  genau Fahrzeug 13. Fahrzeug 12 ist ausser Betrieb, 14 hat
--            keinen Kindersitz. Die Buchung 102 auf Fahrzeug 13 endet
--            um 16 Uhr und gilt nicht als Überschneidung.
-- ---------------------------------------------------------------------
WITH params AS (
    SELECT 1                               AS station_id,
           'Kombi'                         AS category_name,
           TIMESTAMPTZ '2026-12-05 16:00'  AS wanted_start,
           TIMESTAMPTZ '2026-12-05 18:00'  AS wanted_end
),
wanted_features AS (
    SELECT feature_id
    FROM feature
    WHERE name IN ('Kindersitz', 'Winterreifen')
)
SELECT v.vehicle_id, v.plate, c.name AS kategorie, s.name AS station
FROM params p
JOIN vehicle  v ON v.station_id  = p.station_id
JOIN category c ON c.category_id = v.category_id AND c.name = p.category_name
JOIN station  s ON s.station_id  = v.station_id
WHERE v.status = 'available'
  -- keine nicht stornierte Buchung, die das Zeitfenster überlappt
  AND NOT EXISTS (
      SELECT 1
      FROM booking b
      WHERE b.vehicle_id = v.vehicle_id
        AND b.status <> 'cancelled'
        AND b.start_time < p.wanted_end
        AND b.end_time   > p.wanted_start
  )
  -- kein gewünschtes Merkmal, das dem Fahrzeug fehlt
  AND NOT EXISTS (
      SELECT 1
      FROM wanted_features w
      WHERE NOT EXISTS (
          SELECT 1
          FROM vehicle_feature vf
          WHERE vf.vehicle_id = v.vehicle_id
            AND vf.feature_id = w.feature_id
      )
  )
ORDER BY v.vehicle_id;


-- ---------------------------------------------------------------------
-- Q4 | Buchung anlegen (UC1) - Datenänderung 1
-- Daniel Frei bucht das in Q3 gefundene Fahrzeug 13 mit Kindersitz und
-- Winterreifen. Buchung und angeforderte Merkmale werden in einer
-- Anweisung angelegt (INSERT im WITH-Teil, RETURNING liefert die neue ID).
-- Geprüft wird durch die Datenbank selbst: EXCLUDE-Constraint gegen
-- Doppelbuchungen, Trigger für Member-Berechtigung und Merkmale.
-- Erwartet:  neue Buchung 139 mit den Merkmalen 1 und 4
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
-- (genauer betrachtet in P5).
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
  AND v.vehicle_id = b.vehicle_id;

UPDATE booking
SET status = 'completed'
WHERE booking_id = 124;

COMMIT;


-- ---------------------------------------------------------------------
-- Q7 | Auslastung pro Fahrzeug und Monat (Stationspartner, FF2)
-- Frage:     Wie viele Stunden war jedes Fahrzeug von September bis
--            November gebucht und wie viel Prozent des Monats ist das?
-- Technik:   CTE, Aggregation und Gruppierung nach Monat
-- Annahme:   Eine Buchung zählt in den Monat, in dem sie beginnt.
--            Buchung 115 (31.10. 20 Uhr bis 01.11. 10 Uhr) zählt deshalb
--            mit 14 Stunden ganz zum Oktober (Grenze, siehe G4 in 04).
-- Erwartet:  Fahrzeug 14 im September 12 h, im Oktober 14 h, im
--            November keine Zeile; stornierte Buchungen zählen nicht
-- ---------------------------------------------------------------------
WITH booked AS (
    SELECT b.vehicle_id,
           date_trunc('month', b.start_time) AS monat,
           extract(epoch FROM b.end_time - b.start_time) / 3600 AS stunden
    FROM booking b
    WHERE b.status <> 'cancelled'
      AND b.start_time >= TIMESTAMPTZ '2026-09-01'
      AND b.start_time <  TIMESTAMPTZ '2026-12-01'
)
SELECT v.vehicle_id,
       v.plate,
       bk.monat::date                  AS monat,
       count(*)                        AS buchungen,
       round(sum(bk.stunden), 1)       AS gebuchte_stunden,
       round(100 * sum(bk.stunden)
             / (extract(epoch FROM (bk.monat + INTERVAL '1 month') - bk.monat) / 3600), 1) AS auslastung_prozent
FROM booked bk
JOIN vehicle v ON v.vehicle_id = bk.vehicle_id
GROUP BY v.vehicle_id, v.plate, bk.monat
ORDER BY v.vehicle_id, bk.monat;


-- ---------------------------------------------------------------------
-- Q8 | Umsatz pro Station und Kategorie (Geschäftsstelle, FF3)
-- Frage:     Welcher Umsatz wurde pro Station und Fahrzeugkategorie erzielt?
-- Technik:   Join über fünf Tabellen, Aggregation
-- Hinweis:   Die Station ist die aktuelle Heimstation des Fahrzeugs
--            (Counterexample aus P2: Verlegungen werden nicht historisiert).
-- Erwartet:  8 Gruppen (Lichtensteig hat keinen Transporter); die Summe
--            aller Gruppen entspricht der Summe aller Trip-Kosten
-- ---------------------------------------------------------------------
SELECT s.name        AS station,
       c.name        AS kategorie,
       count(*)      AS fahrten,
       sum(t.cost)   AS umsatz
FROM trip t
JOIN booking  b ON b.booking_id  = t.booking_id
JOIN vehicle  v ON v.vehicle_id  = b.vehicle_id
JOIN station  s ON s.station_id  = v.station_id
JOIN category c ON c.category_id = v.category_id
GROUP BY s.station_id, s.name, c.category_id, c.name
ORDER BY s.name, umsatz DESC;


-- ---------------------------------------------------------------------
-- Q9 | Umsatz pro Kategorie im November, auch ohne Umsatz (Geschäftsstelle)
-- Frage:     Wie viel Umsatz brachte jede Kategorie im November, auch
--            wenn es keine Fahrten gab?
-- Technik:   LEFT JOIN-Kette ab category, Zeitfilter in der ON-Bedingung
--            und nicht im WHERE (sonst verschwindet die Kategorie ohne
--            Fahrten wieder, siehe V55 in 04), COALESCE für 0 statt NULL
-- Erwartet:  4 Zeilen, Elektro-Kleinwagen mit 0 Fahrten und Umsatz 0
-- ---------------------------------------------------------------------
SELECT c.name                      AS kategorie,
       count(t.booking_id)         AS fahrten,
       coalesce(sum(t.cost), 0)    AS umsatz
FROM category c
LEFT JOIN vehicle v ON v.category_id = c.category_id
LEFT JOIN booking b ON b.vehicle_id  = v.vehicle_id
LEFT JOIN trip    t ON t.booking_id  = b.booking_id
                   AND t.actual_start >= TIMESTAMPTZ '2026-11-01'
                   AND t.actual_start <  TIMESTAMPTZ '2026-12-01'
GROUP BY c.category_id, c.name
ORDER BY umsatz DESC, c.name;


-- ---------------------------------------------------------------------
-- Q10 | Fahrzeuge kurz vor dem Service (Flottenteam, FF4)
-- Frage:     Welche Fahrzeuge sind höchstens 1000 km vom nächsten
--            Service entfernt oder schon darüber?
-- Technik:   berechnete Spalte, Filter, Sortierung
-- Erwartet:  13 (-500), 32 (0), 10 (300), 15 (500), 21 (800), 23 (1000);
--            das ausgemusterte Fahrzeug 24 fehlt, obwohl es "fällig" wäre
-- ---------------------------------------------------------------------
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
  AND v.next_service_km - v.current_km <= 1000
ORDER BY km_bis_service, v.vehicle_id;


-- ---------------------------------------------------------------------
-- Q11 | Schwere Schäden pro 1000 km je Kategorie (Flottenteam, FF5)
-- Frage:     Welche Kategorie hat die meisten schweren Schäden pro 1000
--            gefahrene Kilometer?
-- Technik:   zwei CTEs, die je für sich aggregieren (sonst vervielfacht
--            der Join Trips x Meldungen die Kilometer, siehe V53 in 04),
--            bedingte Aggregation mit SUM(CASE ...), NULLIF gegen
--            Division durch 0
-- Erwartet:  Kombi 3 schwere auf 2051 km (1.463), Kleinwagen 1 auf
--            862 km (1.160), Transporter 0 (0.000), Elektro-Kleinwagen
--            ohne Kilometer (NULL, am Schluss)
-- ---------------------------------------------------------------------
WITH km_per_category AS (
    SELECT v.category_id,
           sum(t.km_end - t.km_start) AS km
    FROM trip t
    JOIN booking b ON b.booking_id = t.booking_id
    JOIN vehicle v ON v.vehicle_id = b.vehicle_id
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
LEFT JOIN damage_per_category d ON d.category_id = c.category_id
ORDER BY schwere_pro_1000_km DESC NULLS LAST;


-- ---------------------------------------------------------------------
-- Q12 | Umsatzstärkste Fahrzeuge je Kategorie (Geschäftsstelle)
-- Frage:     Welche drei Fahrzeuge jeder Kategorie bringen am meisten
--            Umsatz und welchen Anteil am Kategorienumsatz haben sie?
-- Technik:   Window Functions: RANK() und SUM() OVER (PARTITION BY ...)
--            Ein Fahrzeug bleibt dabei eine eigene Zeile, anders als bei
--            GROUP BY. RANK statt ROW_NUMBER, damit bei gleichem Umsatz
--            kein Fahrzeug willkürlich wegfällt (dann evtl. mehr als 3).
-- Erwartet:  Kleinwagen und Kombi je 3 Zeilen, Transporter 2 Zeilen
--            (es gibt nur 2), Elektro-Kleinwagen fehlt (kein Umsatz)
-- ---------------------------------------------------------------------
WITH revenue_per_vehicle AS (
    SELECT v.vehicle_id,
           v.plate,
           v.category_id,
           sum(t.cost) AS umsatz
    FROM trip t
    JOIN booking b ON b.booking_id = t.booking_id
    JOIN vehicle v ON v.vehicle_id = b.vehicle_id
    GROUP BY v.vehicle_id, v.plate, v.category_id
),
ranked AS (
    SELECT r.*,
           RANK() OVER (PARTITION BY r.category_id ORDER BY r.umsatz DESC) AS rang,
           round(100 * r.umsatz / sum(r.umsatz) OVER (PARTITION BY r.category_id), 1) AS anteil_prozent
    FROM revenue_per_vehicle r
)
SELECT c.name AS kategorie, rk.rang, rk.vehicle_id, rk.plate, rk.umsatz, rk.anteil_prozent
FROM ranked rk
JOIN category c ON c.category_id = rk.category_id
WHERE rk.rang <= 3
ORDER BY c.name, rk.rang, rk.vehicle_id;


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
-- Ergebnis mehr liefert (siehe V54 in 04).
-- Erwartet: Jonas Ammann
SELECT m.member_id, m.first_name, m.last_name, m.email
FROM member m
WHERE NOT EXISTS (
    SELECT 1
    FROM booking b
    WHERE b.member_id = m.member_id
)
ORDER BY m.member_id;

-- Q14b: Welche nicht ausgemusterten Fahrzeuge hatten im November keine Fahrt?
-- Erwartet: 14 (letzte Fahrt begann am 31.10.), 21, 32
SELECT vehicle_id, plate
FROM vehicle
WHERE status <> 'retired'
EXCEPT
SELECT v.vehicle_id, v.plate
FROM trip t
JOIN booking b ON b.booking_id = t.booking_id
JOIN vehicle v ON v.vehicle_id = b.vehicle_id
WHERE t.actual_start >= TIMESTAMPTZ '2026-11-01'
  AND t.actual_start <  TIMESTAMPTZ '2026-12-01'
ORDER BY vehicle_id;
