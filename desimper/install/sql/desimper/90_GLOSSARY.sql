--
-- PostgreSQL database dump
--






SET statement_timeout = 0;
SET lock_timeout = 0;


SET client_encoding = 'UTF8';
SET standard_conforming_strings = on;

SET check_function_bodies = false;
SET xmloption = content;
SET client_min_messages = warning;
SET row_security = off;

--
-- Data for Name: hydro_codes_d8; Type: TABLE DATA; Schema: desimper; Owner: -
--

INSERT INTO desimper.hydro_codes_d8 (code, dl, dc) VALUES (1, 0, 1);
INSERT INTO desimper.hydro_codes_d8 (code, dl, dc) VALUES (2, -1, 1);
INSERT INTO desimper.hydro_codes_d8 (code, dl, dc) VALUES (3, -1, 0);
INSERT INTO desimper.hydro_codes_d8 (code, dl, dc) VALUES (4, -1, -1);
INSERT INTO desimper.hydro_codes_d8 (code, dl, dc) VALUES (5, 0, -1);
INSERT INTO desimper.hydro_codes_d8 (code, dl, dc) VALUES (6, 1, -1);
INSERT INTO desimper.hydro_codes_d8 (code, dl, dc) VALUES (7, 1, 0);
INSERT INTO desimper.hydro_codes_d8 (code, dl, dc) VALUES (8, 1, 1);


--
-- Data for Name: nomenclature_destinations; Type: TABLE DATA; Schema: desimper; Owner: -
--

INSERT INTO desimper.nomenclature_destinations (id, code, libelle) VALUES (1, 'PLA', 'Place');
INSERT INTO desimper.nomenclature_destinations (id, code, libelle) VALUES (2, 'PAJ', 'Parc et jardin');
INSERT INTO desimper.nomenclature_destinations (id, code, libelle) VALUES (3, 'PAR', 'Parking');
INSERT INTO desimper.nomenclature_destinations (id, code, libelle) VALUES (4, 'ECO', 'École');
INSERT INTO desimper.nomenclature_destinations (id, code, libelle) VALUES (5, 'VOI', 'Voirie');
INSERT INTO desimper.nomenclature_destinations (id, code, libelle) VALUES (6, 'CDO', 'Cheminement doux');
INSERT INTO desimper.nomenclature_destinations (id, code, libelle) VALUES (7, 'AUT', 'Autre');


--
-- Data for Name: nomenclature_hypotheses_permeabilite; Type: TABLE DATA; Schema: desimper; Owner: -
--

INSERT INTO desimper.nomenclature_hypotheses_permeabilite (id, code, libelle, permeabilite) VALUES (4, 'AUTRE', 'Autre (valeur saisie)', NULL);
INSERT INTO desimper.nomenclature_hypotheses_permeabilite (id, code, libelle, permeabilite) VALUES (1, 'HF', 'Hypothèse favorable (1e-05 m/s)', 0.00001);
INSERT INTO desimper.nomenclature_hypotheses_permeabilite (id, code, libelle, permeabilite) VALUES (2, 'HM', 'Hypothèse moyenne (1e-06 m/s)', 0.000001);
INSERT INTO desimper.nomenclature_hypotheses_permeabilite (id, code, libelle, permeabilite) VALUES (3, 'HD', 'Hypothèse défavorable (3e-07 m/s)', 0.0000003);


--
-- Data for Name: nomenclature_montana; Type: TABLE DATA; Schema: desimper; Owner: -
--



--
-- Data for Name: nomenclature_pollution; Type: TABLE DATA; Schema: desimper; Owner: -
--

INSERT INTO desimper.nomenclature_pollution (id, code, libelle) VALUES (1, 'NON', 'Non');
INSERT INTO desimper.nomenclature_pollution (id, code, libelle) VALUES (2, 'PCH', 'Pollution chronique');
INSERT INTO desimper.nomenclature_pollution (id, code, libelle) VALUES (3, 'AUT', 'Autre type de pollution');


--
-- Data for Name: nomenclature_revetements; Type: TABLE DATA; Schema: desimper; Owner: -
--

INSERT INTO desimper.nomenclature_revetements (id, code, libelle, impermeable, coef_ruissellement) VALUES (1, 'PDR', 'Pavés drainants', false, 0.3);
INSERT INTO desimper.nomenclature_revetements (id, code, libelle, impermeable, coef_ruissellement) VALUES (2, 'RDR', 'Revêtement drainant', false, 0.3);
INSERT INTO desimper.nomenclature_revetements (id, code, libelle, impermeable, coef_ruissellement) VALUES (3, 'EV', 'Espaces verts', false, 0.2);
INSERT INTO desimper.nomenclature_revetements (id, code, libelle, impermeable, coef_ruissellement) VALUES (4, 'SS', 'Sol souple', false, 0.3);
INSERT INTO desimper.nomenclature_revetements (id, code, libelle, impermeable, coef_ruissellement) VALUES (5, 'SR', 'Stabilisé renforcé', false, 0.3);
INSERT INTO desimper.nomenclature_revetements (id, code, libelle, impermeable, coef_ruissellement) VALUES (6, 'GR', 'Graviers', false, 0.2);
INSERT INTO desimper.nomenclature_revetements (id, code, libelle, impermeable, coef_ruissellement) VALUES (7, 'DA', 'Dalles alvéolaires', false, 0.3);
INSERT INTO desimper.nomenclature_revetements (id, code, libelle, impermeable, coef_ruissellement) VALUES (9, 'EN', 'Enrobé', true, 1);
INSERT INTO desimper.nomenclature_revetements (id, code, libelle, impermeable, coef_ruissellement) VALUES (10, 'PND', 'Pavés non drainants', true, 1);
INSERT INTO desimper.nomenclature_revetements (id, code, libelle, impermeable, coef_ruissellement) VALUES (11, 'SRC', 'Stabilisé renforcé compacté', true, 1);
INSERT INTO desimper.nomenclature_revetements (id, code, libelle, impermeable, coef_ruissellement) VALUES (12, 'TOI', 'Toiture', true, 1);
INSERT INTO desimper.nomenclature_revetements (id, code, libelle, impermeable, coef_ruissellement) VALUES (13, 'ASI', 'Autre surface imperméable', true, 1);
INSERT INTO desimper.nomenclature_revetements (id, code, libelle, impermeable, coef_ruissellement) VALUES (8, 'ASP', 'Autre surface perméable', false, 0.5);


--
-- Data for Name: nomenclature_type_projet; Type: TABLE DATA; Schema: desimper; Owner: -
--

INSERT INTO desimper.nomenclature_type_projet (id, code, libelle) VALUES (1, 'REQ', 'Requalification');
INSERT INTO desimper.nomenclature_type_projet (id, code, libelle) VALUES (2, 'CRE', 'Création');


--
-- Data for Name: nomenclature_usages_surface; Type: TABLE DATA; Schema: desimper; Owner: -
--

INSERT INTO desimper.nomenclature_usages_surface (id, code, libelle) VALUES (1, 'TRO', 'Trottoir');
INSERT INTO desimper.nomenclature_usages_surface (id, code, libelle) VALUES (2, 'PCY', 'Piste cyclable');
INSERT INTO desimper.nomenclature_usages_surface (id, code, libelle) VALUES (3, 'CEC', 'Cours d''école');
INSERT INTO desimper.nomenclature_usages_surface (id, code, libelle) VALUES (4, 'PLA', 'Place');
INSERT INTO desimper.nomenclature_usages_surface (id, code, libelle) VALUES (5, 'PAR', 'Parvis');
INSERT INTO desimper.nomenclature_usages_surface (id, code, libelle) VALUES (6, 'CHA', 'Chaussée');


--
-- Data for Name: nomenclature_vigilance; Type: TABLE DATA; Schema: desimper; Owner: -
--

INSERT INTO desimper.nomenclature_vigilance (id, code, libelle, description) VALUES (1, 'PENTE_2_5', 'Pente entre 2 et 5 %', 'Votre ouvrage est situé dans un secteur où la pente est comprise entre 2 et 5%, un cloisonnement sera donc à mettre en place au niveau de l''ouvrage afin d''optimiser les hauteurs d''eau stockées.');
INSERT INTO desimper.nomenclature_vigilance (id, code, libelle, description) VALUES (2, 'PENTE_SUP_5', 'Pente supérieure à 5 %', 'Votre ouvrage est concerné par une pente supérieure à 5%, si la topographie du site n''est pas modifiée localement, le stockage dans cet ouvrage sera difficile à mettre en œuvre.');
INSERT INTO desimper.nomenclature_vigilance (id, code, libelle, description) VALUES (3, 'COEF_CONCENTRATION', 'Coefficient de concentration élevé', 'Le coefficient de concentration de l''ouvrage (rapport entre surface perméable et surface d''apport) est important, les hauteurs à stocker dans l''ouvrage concerné risquent d''être trop élevées.');
INSERT INTO desimper.nomenclature_vigilance (id, code, libelle, description) VALUES (4, 'BV_OUVRAGE', 'Bassins d''apport des ouvrages incohérents', 'Les bassins d''apport de la surface de stockage ne suivent pas la topographie actuelle du site, votre projet nécessitera donc la modification des pentes du site d''étude');


--
-- Name: nomenclature_destinations_id_seq; Type: SEQUENCE SET; Schema: desimper; Owner: -
--

SELECT pg_catalog.setval('desimper.nomenclature_destinations_id_seq', 7, true);


--
-- Name: nomenclature_hypotheses_permeabilite_id_seq; Type: SEQUENCE SET; Schema: desimper; Owner: -
--

SELECT pg_catalog.setval('desimper.nomenclature_hypotheses_permeabilite_id_seq', 4, true);


--
-- Name: nomenclature_montana_id_seq; Type: SEQUENCE SET; Schema: desimper; Owner: -
--

SELECT pg_catalog.setval('desimper.nomenclature_montana_id_seq', 1, false);


--
-- Name: nomenclature_pollution_id_seq; Type: SEQUENCE SET; Schema: desimper; Owner: -
--

SELECT pg_catalog.setval('desimper.nomenclature_pollution_id_seq', 3, true);


--
-- Name: nomenclature_revetements_id_seq; Type: SEQUENCE SET; Schema: desimper; Owner: -
--

SELECT pg_catalog.setval('desimper.nomenclature_revetements_id_seq', 13, true);


--
-- Name: nomenclature_type_projet_id_seq; Type: SEQUENCE SET; Schema: desimper; Owner: -
--

SELECT pg_catalog.setval('desimper.nomenclature_type_projet_id_seq', 2, true);


--
-- Name: nomenclature_usages_surface_id_seq; Type: SEQUENCE SET; Schema: desimper; Owner: -
--

SELECT pg_catalog.setval('desimper.nomenclature_usages_surface_id_seq', 6, true);


--
-- Name: nomenclature_vigilance_id_seq; Type: SEQUENCE SET; Schema: desimper; Owner: -
--

SELECT pg_catalog.setval('desimper.nomenclature_vigilance_id_seq', 4, true);


--
-- PostgreSQL database dump complete
--



