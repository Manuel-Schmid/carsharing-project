-- =====================================================================
-- Carsharing-Datenbank: Testdaten
--
-- Vollständig synthetische Daten (Namen, Adressen und Kennzeichen sind
-- erfunden, E-Mails unter example.ch). Die Daten sind klein, decken aber
-- gezielt normale Fälle, Grenzfälle und die Fehlerfälle aus
-- 04_validation.sql ab. Grenzfälle sind mit [GF] markiert.
--
-- Das Skript ist für einen Lauf direkt nach 01_schema.sql gedacht. Ein
-- zweiter Lauf scheitert an den festen IDs, dann zuerst 01 neu ausführen.
--
-- Stichtag aller Auswertungen: Dienstag, 01.12.2026, 10:00 Uhr.
-- Buchungen davor sind Vergangenheit, Buchungen danach Zukunft. Damit
-- liefern die Queries immer dasselbe Ergebnis, unabhängig von now().
--
-- Die IDs werden mit OVERRIDING SYSTEM VALUE fest vergeben, damit die
-- Beispiele aus dem Design Log P3 soweit möglich wiederzufinden sind
-- (Fahrzeug 12, Buchung 101, Meldung 7, SG 123456 auf Fahrzeug 30).
-- Abweichungen, weil sich die Beispiele im Design Log gegenseitig
-- ausschliessen: Fahrzeug 12 ist nicht ausgemustert, sondern nach
-- Meldung 7 ausser Betrieb (ausgemustert sind 16 und 24). Das Beispiel
-- 10-14 / 13-15 / 14-16 Uhr wird deshalb auf Fahrzeug 13 geprüft, wohin
-- Buchung 101 umgebucht wurde.
-- Am Schluss werden die Sequenzen nachgeführt, damit neue Zeilen danach
-- normal nummeriert werden.
-- =====================================================================

SET client_encoding = 'UTF8';
SET TIME ZONE 'Europe/Zurich';
SET search_path TO carsharing, public;

BEGIN;

-- ---------------------------------------------------------------------
-- Kategorien
-- ---------------------------------------------------------------------
INSERT INTO category (category_id, name, hourly_rate, km_rate) OVERRIDING SYSTEM VALUE VALUES
    (1, 'Kleinwagen',         8.00, 0.50),
    (2, 'Kombi',             10.00, 0.60),
    (3, 'Transporter',       15.00, 0.80),
    (4, 'Elektro-Kleinwagen', 9.00, 0.40);  -- [GF] Kategorie ohne Fahrzeuge

-- ---------------------------------------------------------------------
-- Ausstattungsmerkmale
-- ---------------------------------------------------------------------
INSERT INTO feature (feature_id, name) OVERRIDING SYSTEM VALUE VALUES
    (1, 'Kindersitz'),
    (2, 'Anhängerkupplung'),
    (3, 'Veloträger'),
    (4, 'Winterreifen'),
    (5, 'Dachbox'),
    (6, 'Navigationssystem'),
    (7, 'Rollstuhlrampe');  -- [GF] Merkmal, das kein Fahrzeug hat

-- ---------------------------------------------------------------------
-- Stationen
-- ---------------------------------------------------------------------
INSERT INTO station (station_id, name, street, zip, city, capacity) OVERRIDING SYSTEM VALUE VALUES
    (1, 'St. Gallen Bahnhof',   'Bahnhofplatz 1',     '9000', 'St. Gallen',   8),
    (2, 'Wattwil Bahnhof',      'Bahnhofstrasse 5',   '9630', 'Wattwil',      5),
    (3, 'Lichtensteig Altstadt','Hauptgasse 12',      '9620', 'Lichtensteig', 2),  -- [GF] 3 Fahrzeuge bei Kapazität 2
    (4, 'Brunnadern Dorf',      'Dorfstrasse 3',      '9125', 'Brunnadern',   2);  -- [GF] Station ohne Fahrzeuge

-- ---------------------------------------------------------------------
-- Fahrzeuge
-- current_km entspricht dem km_end der letzten Fahrt (siehe trip unten)
-- ---------------------------------------------------------------------
INSERT INTO vehicle (vehicle_id, plate, status, current_km, next_service_km, station_id, category_id) OVERRIDING SYSTEM VALUE VALUES
    -- St. Gallen
    (10, 'SG 100101', 'available',       44700,  45000, 1, 1),  -- [GF] 300 km bis Service
    (11, 'SG 100102', 'available',       18000,  30000, 1, 1),
    (12, 'SG 100103', 'out_of_service',  58000,  60000, 1, 2),  -- nach schwerem Schaden (Meldung 7) ausser Betrieb
    (13, 'SG 100104', 'available',       61000,  60500, 1, 2),  -- [GF] Service bereits überfällig
    (14, 'SG 100105', 'available',       30000,  45000, 1, 2),
    (15, 'SG 100106', 'available',       89500,  90000, 1, 3),
    (16, NULL,        'retired',        210000, 210000, 1, 1),  -- [GF] ausgemustert, ohne Kennzeichen
    -- Wattwil
    (20, 'SG 200201', 'available',        9000,  15000, 2, 1),
    (21, 'SG 200202', 'available',       54200,  55000, 2, 2),  -- [GF] 800 km bis Service
    (22, 'SG 200203', 'available',       33000,  45000, 2, 2),
    (23, 'SG 200204', 'available',      119500, 120500, 2, 3),  -- [GF] genau 1000 km bis Service
    (24, NULL,        'retired',        150000, 150000, 2, 2),  -- [GF] zweites Fahrzeug ohne Kennzeichen, Service "fällig"
    -- Lichtensteig
    (30, 'SG 123456', 'available',       12080,  20000, 3, 1),
    (31, 'SG 300302', 'available',       41000,  50000, 3, 2),
    (32, 'SG 300303', 'out_of_service',  70000,  70000, 3, 2);  -- [GF] in der Werkstatt, keine Buchungen

-- ---------------------------------------------------------------------
-- Ausstattung der Fahrzeuge (equippedWith)
-- ---------------------------------------------------------------------
INSERT INTO vehicle_feature (vehicle_id, feature_id) VALUES
    (10, 4), (10, 6),
    (11, 1), (11, 4),
    (12, 1), (12, 2), (12, 3), (12, 4),
    (13, 1), (13, 3), (13, 4),
    (14, 2), (14, 4),
    (15, 2), (15, 6),
    (16, 4),
    (20, 4),
    (21, 1), (21, 4), (21, 5),
    (22, 1), (22, 4), (22, 5),
    (23, 2),
    (30, 4),
    (31, 1), (31, 3),
    (32, 1), (32, 4);

-- ---------------------------------------------------------------------
-- Member
-- ---------------------------------------------------------------------
INSERT INTO member (member_id, email, first_name, last_name, licence_valid_until, is_blocked) OVERRIDING SYSTEM VALUE VALUES
    ( 1, 'anna.meier@example.ch',    'Anna',   'Meier',   '2031-04-30', false),
    ( 2, 'beat.keller@example.ch',   'Beat',   'Keller',  '2029-09-15', false),
    ( 3, 'carla.huber@example.ch',   'Carla',  'Huber',   '2026-12-08', false),  -- [GF] Ausweis läuft am 08.12.2026 ab
    ( 4, 'daniel.frei@example.ch',   'Daniel', 'Frei',    '2033-01-31', false),
    ( 5, 'eva.brunner@example.ch',   'Eva',    'Brunner', '2030-06-30', false),
    ( 6, 'fabian.graf@example.ch',   'Fabian', 'Graf',    '2028-03-31', false),
    ( 7, 'gina.baumann@example.ch',  'Gina',   'Baumann', '2032-11-30', false),
    ( 8, 'hans.wyss@example.ch',     'Hans',   'Wyss',    '2030-02-28', true),   -- [GF] gesperrt, hat alte Buchungen
    ( 9, 'ines.kunz@example.ch',     'Ines',   'Kunz',    '2026-10-31', false),  -- [GF] Ausweis abgelaufen
    (10, 'jonas.ammann@example.ch',  'Jonas',  'Ammann',  '2034-05-31', false),  -- [GF] Member ohne Buchungen
    (11, 'karin.lutz@example.ch',    'Karin',  'Lutz',    '2029-12-31', false),
    (12, 'luca.berger@example.ch',   'Luca',   'Berger',  '2031-08-31', false);

-- ---------------------------------------------------------------------
-- Buchungen
-- Abgeschlossene Buchungen werden direkt als 'completed' erfasst. Die drei
-- Buchungen, die später umgebucht werden (101, 111, 131), stehen hier
-- noch mit ihrem ursprünglichen Fahrzeug und werden weiter unten im
-- gleichen Ablauf wie im Betrieb umgebucht.
-- ---------------------------------------------------------------------
INSERT INTO booking (booking_id, start_time, end_time, status, member_id, vehicle_id) OVERRIDING SYSTEM VALUE VALUES
    -- Station St. Gallen
    (101, '2026-12-05 10:00', '2026-12-05 14:00', 'confirmed',  1, 12),  -- Familie, Kombi mit Kindersitz, wird nach Meldung 7 umgebucht
    (102, '2026-12-05 14:00', '2026-12-05 16:00', 'confirmed',  3, 13),  -- [GF] grenzt direkt an 101 (nach Umbuchung auf 13)
    (103, '2026-09-05 09:00', '2026-09-05 13:00', 'completed',  1, 10),
    (104, '2026-10-12 08:00', '2026-10-12 18:00', 'completed',  2, 10),
    (105, '2026-11-14 10:00', '2026-11-14 12:00', 'completed',  3, 10),
    (106, '2026-09-20 14:00', '2026-09-20 20:00', 'completed',  4, 11),
    (107, '2026-10-03 09:00', '2026-10-03 12:00', 'completed',  8, 11),  -- Hans vor seiner Sperre
    (108, '2026-11-21 08:00', '2026-11-21 11:00', 'completed',  5, 11),
    (109, '2026-10-10 10:00', '2026-10-10 14:00', 'completed',  6, 12),
    (110, '2026-11-27 13:00', '2026-11-27 18:00', 'completed',  7, 12),  -- nach dieser Fahrt meldet Gina den Schaden (Meldung 7)
    (111, '2026-12-12 09:00', '2026-12-12 17:00', 'confirmed', 11, 12),  -- wird mangels Ersatz storniert
    (112, '2026-11-07 07:00', '2026-11-07 19:00', 'completed',  2, 13),
    (113, '2026-12-05 12:00', '2026-12-05 15:00', 'cancelled',  5, 13),  -- [GF] storniert, überlappt 101 und 102
    (114, '2026-09-26 08:00', '2026-09-26 20:00', 'completed',  6, 14),
    (115, '2026-10-31 20:00', '2026-11-01 10:00', 'completed',  4, 14),  -- [GF] über die Monatsgrenze
    (116, '2026-12-03 08:00', '2026-12-03 12:00', 'confirmed', 12, 14),
    (117, '2026-09-12 07:00', '2026-09-12 17:00', 'completed',  7, 15),
    (118, '2026-10-24 08:00', '2026-10-24 16:00', 'completed',  1, 15),
    (119, '2026-11-28 09:00', '2026-11-28 13:00', 'completed',  2, 15),
    (120, '2026-12-02 07:00', '2026-12-02 12:00', 'confirmed', 11, 15),
    (121, '2026-09-01 10:00', '2026-09-01 15:00', 'completed',  3, 16),  -- letzte Fahrt vor dem Motorschaden
    -- Station Wattwil
    (122, '2026-10-15 09:00', '2026-10-15 12:00', 'completed',  9, 20),  -- Ines, damals Ausweis noch gültig
    (123, '2026-11-18 13:00', '2026-11-18 17:00', 'completed',  5, 20),
    (124, '2026-12-01 08:00', '2026-12-01 12:00', 'confirmed',  6, 20),  -- [GF] läuft am Stichtag gerade, noch kein Trip
    (125, '2026-09-19 08:00', '2026-09-19 18:00', 'completed', 11, 21),
    (126, '2026-10-17 09:00', '2026-10-17 17:00', 'completed', 12, 21),
    (127, '2026-11-22 10:00', '2026-11-22 14:00', 'cancelled',  4, 21),  -- storniert, ohne Trip
    (128, '2026-12-06 09:00', '2026-12-06 18:00', 'confirmed',  7, 21),
    (129, '2026-10-04 08:00', '2026-10-04 20:00', 'completed',  1, 22),
    (130, '2026-11-08 08:00', '2026-11-08 12:00', 'completed',  2, 22),
    (131, '2026-10-25 09:00', '2026-10-25 13:00', 'confirmed', 12, 22),  -- [GF] wird zweimal umgebucht (Meldungen 8 und 9)
    (132, '2026-09-27 08:00', '2026-09-27 16:00', 'completed',  8, 23),
    (133, '2026-11-15 07:00', '2026-11-15 15:00', 'completed',  6, 23),
    -- Station Lichtensteig
    (134, '2026-10-02 10:00', '2026-10-02 13:00', 'completed',  3, 30),
    (135, '2026-11-29 09:00', '2026-11-29 12:00', 'completed', 12, 30),
    (136, '2026-12-10 10:00', '2026-12-10 14:00', 'confirmed',  2, 30),
    (137, '2026-11-01 09:00', '2026-11-01 17:00', 'completed',  4, 31),
    (138, '2026-12-04 10:00', '2026-12-04 18:00', 'confirmed',  5, 31);

-- ---------------------------------------------------------------------
-- Angeforderte Merkmale (requests)
-- ---------------------------------------------------------------------
INSERT INTO booking_feature (booking_id, feature_id) VALUES
    (101, 1),           -- Kindersitz
    (102, 4),           -- Winterreifen
    (106, 1),
    (111, 2), (111, 3), -- Anhängerkupplung und Veloträger: hat an der Station nur Fahrzeug 12
    (114, 2),
    (117, 2),
    (125, 1), (125, 5),
    (128, 1),
    (137, 3),
    (138, 1), (138, 3);

-- ---------------------------------------------------------------------
-- Schadensmeldungen
-- ---------------------------------------------------------------------
INSERT INTO damage_report (report_id, reported_at, severity, description, vehicle_id, member_id) OVERRIDING SYSTEM VALUE VALUES
    (1, '2026-10-12 18:20', 'minor',    'Kratzer an der hinteren Stossstange',                     10,  2),
    (2, '2026-09-26 20:10', 'moderate', 'Delle in der Fahrertür',                                   14,  6),
    (3, '2026-09-19 18:05', 'minor',    'Steinschlag in der Windschutzscheibe',                     21, 11),
    (4, '2026-09-12 17:20', 'moderate', 'Hecktür des Laderaums schliesst nicht mehr richtig',       15,  7),
    (5, '2026-09-01 15:20', 'severe',   'Motorschaden, Fahrzeug nicht mehr fahrbereit',             16,  3),  -- [GF] schwer, aber keine künftigen Buchungen
    (6, '2026-11-29 12:05', 'minor',    'Innenraum stark verschmutzt',                              30, 12),
    (7, '2026-11-27 18:30', 'severe',   'Unfallschaden an der Front, Fahrzeug nicht fahrbereit',    12,  7),
    (8, '2026-10-20 08:15', 'severe',   'Bremsen defekt, Warnleuchte leuchtet dauerhaft',           22,  1),
    (9, '2026-10-23 15:40', 'severe',   'Getriebeschaden, Gänge lassen sich nicht mehr einlegen',   21, 12);

-- ---------------------------------------------------------------------
-- Umbuchungen, im gleichen Ablauf wie im Betrieb: zuerst die Umbuchung
-- protokollieren, dann die Buchung auf das Ersatzfahrzeug setzen bzw.
-- stornieren. Der Trigger auf reassignment prüft dabei, dass die Buchung
-- zum beschädigten Fahrzeug gehört.
-- ---------------------------------------------------------------------

-- Meldung 8 (Fahrzeug 22): Buchung 131 auf Fahrzeug 21
INSERT INTO reassignment (reassignment_id, reassigned_at, member_notified, report_id, booking_id, new_vehicle_id) OVERRIDING SYSTEM VALUE
VALUES (1, '2026-10-20 09:00', true, 8, 131, 21);
UPDATE booking SET vehicle_id = 21 WHERE booking_id = 131;

-- Meldung 9 (Fahrzeug 21): dieselbe Buchung zurück auf das reparierte Fahrzeug 22
INSERT INTO reassignment (reassignment_id, reassigned_at, member_notified, report_id, booking_id, new_vehicle_id) OVERRIDING SYSTEM VALUE
VALUES (2, '2026-10-23 16:30', true, 9, 131, 22);
UPDATE booking SET vehicle_id = 22 WHERE booking_id = 131;

-- Meldung 7 (Fahrzeug 12): Buchung 101 auf Fahrzeug 13, Buchung 111 ohne Ersatz
INSERT INTO reassignment (reassignment_id, reassigned_at, member_notified, report_id, booking_id, new_vehicle_id) OVERRIDING SYSTEM VALUE
VALUES (3, '2026-11-27 19:00', true, 7, 101, 13);
UPDATE booking SET vehicle_id = 13 WHERE booking_id = 101;

INSERT INTO reassignment (reassignment_id, reassigned_at, member_notified, report_id, booking_id, new_vehicle_id) OVERRIDING SYSTEM VALUE
VALUES (4, '2026-11-27 19:00', false, 7, 111, NULL);  -- [GF] NULL = storniert, Member noch nicht benachrichtigt
UPDATE booking SET status = 'cancelled' WHERE booking_id = 111;

-- Buchung 131 wurde danach normal gefahren
UPDATE booking SET status = 'completed' WHERE booking_id = 131;

-- ---------------------------------------------------------------------
-- Fahrten (resultsIn)
-- Die Kosten werden wie beim Abschluss einer Fahrt aus den Tarifen der
-- Kategorie berechnet: Stunden * Stundentarif + Kilometer * Kilometertarif
-- ---------------------------------------------------------------------
INSERT INTO trip (booking_id, actual_start, actual_end, km_start, km_end, cost)
SELECT t.booking_id, t.actual_start, t.actual_end, t.km_start, t.km_end,
       round(extract(epoch FROM t.actual_end - t.actual_start) / 3600 * c.hourly_rate
             + (t.km_end - t.km_start) * c.km_rate, 2)
FROM (VALUES
    (103, '2026-09-05 09:05'::timestamptz, '2026-09-05 12:50'::timestamptz,  44385,  44447),
    (104, '2026-10-12 08:00', '2026-10-12 17:40',  44447,  44662),
    (105, '2026-11-14 10:10', '2026-11-14 12:00',  44662,  44700),
    (106, '2026-09-20 14:00', '2026-09-20 19:45',  17781,  17901),
    (107, '2026-10-03 09:00', '2026-10-03 12:00',  17901,  17946),
    (108, '2026-11-21 08:15', '2026-11-21 10:55',  17946,  18000),
    (109, '2026-10-10 10:00', '2026-10-10 13:50',  57772,  57860),
    (110, '2026-11-27 13:05', '2026-11-27 18:00',  57860,  58000),
    (112, '2026-11-07 07:00', '2026-11-07 18:30',  60690,  61000),
    (114, '2026-09-26 08:00', '2026-09-26 19:30',  29555,  29820),
    (115, '2026-10-31 20:10', '2026-11-01 09:40',  29820,  30000),
    (117, '2026-09-12 07:00', '2026-09-12 16:45',  89036,  89266),
    (118, '2026-10-24 08:00', '2026-10-24 15:20',  89266,  89426),
    (119, '2026-11-28 09:00', '2026-11-28 12:55',  89426,  89500),
    (121, '2026-09-01 10:00', '2026-09-01 15:00', 209905, 210000),
    (122, '2026-10-15 09:00', '2026-10-15 11:45',   8893,   8934),
    (123, '2026-11-18 13:00', '2026-11-18 16:50',   8934,   9000),
    (125, '2026-09-19 08:00', '2026-09-19 17:30',  53730,  54010),
    (126, '2026-10-17 09:10', '2026-10-17 16:55',  54010,  54200),
    (129, '2026-10-04 08:00', '2026-10-04 19:45',  32547,  32877),
    (131, '2026-10-25 09:00', '2026-10-25 12:40',  32877,  32948),
    (130, '2026-11-08 08:00', '2026-11-08 11:50',  32948,  33000),
    (132, '2026-09-27 08:00', '2026-09-27 15:50', 119120, 119325),
    (133, '2026-11-15 07:00', '2026-11-15 14:30', 119325, 119500),
    (134, '2026-10-02 10:00', '2026-10-02 12:45',  12000,  12033),
    (135, '2026-11-29 09:00', '2026-11-29 11:55',  12033,  12080),
    (137, '2026-11-01 09:00', '2026-11-01 16:30',  40855,  41000)
) AS t (booking_id, actual_start, actual_end, km_start, km_end)
JOIN booking  b ON b.booking_id  = t.booking_id
JOIN vehicle  v ON v.vehicle_id  = b.vehicle_id
JOIN category c ON c.category_id = v.category_id;

-- ---------------------------------------------------------------------
-- Sequenzen nach den fest vergebenen IDs nachführen
-- ---------------------------------------------------------------------
SELECT setval(pg_get_serial_sequence('carsharing.category', 'category_id'), (SELECT max(category_id) FROM category));
SELECT setval(pg_get_serial_sequence('carsharing.feature', 'feature_id'), (SELECT max(feature_id) FROM feature));
SELECT setval(pg_get_serial_sequence('carsharing.station', 'station_id'), (SELECT max(station_id) FROM station));
SELECT setval(pg_get_serial_sequence('carsharing.vehicle', 'vehicle_id'), (SELECT max(vehicle_id) FROM vehicle));
SELECT setval(pg_get_serial_sequence('carsharing.member', 'member_id'), (SELECT max(member_id) FROM member));
SELECT setval(pg_get_serial_sequence('carsharing.booking', 'booking_id'), (SELECT max(booking_id) FROM booking));
SELECT setval(pg_get_serial_sequence('carsharing.damage_report', 'report_id'), (SELECT max(report_id) FROM damage_report));
SELECT setval(pg_get_serial_sequence('carsharing.reassignment', 'reassignment_id'), (SELECT max(reassignment_id) FROM reassignment));

COMMIT;

-- kurze Übersicht nach dem Laden
SELECT 'category' AS tabelle, count(*) AS zeilen FROM category
UNION ALL SELECT 'feature', count(*) FROM feature
UNION ALL SELECT 'station', count(*) FROM station
UNION ALL SELECT 'vehicle', count(*) FROM vehicle
UNION ALL SELECT 'vehicle_feature', count(*) FROM vehicle_feature
UNION ALL SELECT 'member', count(*) FROM member
UNION ALL SELECT 'booking', count(*) FROM booking
UNION ALL SELECT 'booking_feature', count(*) FROM booking_feature
UNION ALL SELECT 'trip', count(*) FROM trip
UNION ALL SELECT 'damage_report', count(*) FROM damage_report
UNION ALL SELECT 'reassignment', count(*) FROM reassignment;
