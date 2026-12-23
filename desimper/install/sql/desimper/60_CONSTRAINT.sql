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

SET default_tablespace = '';

-- bassins_apport_automatique bassins_apport_automatique_fk_id_surface_key
ALTER TABLE ONLY desimper.bassins_apport_automatique
    ADD CONSTRAINT bassins_apport_automatique_fk_id_surface_key UNIQUE (fk_id_surface);


-- bassins_apport_automatique bassins_apport_automatique_pkey
ALTER TABLE ONLY desimper.bassins_apport_automatique
    ADD CONSTRAINT bassins_apport_automatique_pkey PRIMARY KEY (id);


-- bassins_apport_externes bassins_apport_externes_pkey
ALTER TABLE ONLY desimper.bassins_apport_externes
    ADD CONSTRAINT bassins_apport_externes_pkey PRIMARY KEY (id);


-- bassins_apport bassins_apport_pkey
ALTER TABLE ONLY desimper.bassins_apport
    ADD CONSTRAINT bassins_apport_pkey PRIMARY KEY (id);


-- bassins_versants bassins_versants_fk_id_projet_corrige_key
ALTER TABLE ONLY desimper.bassins_versants
    ADD CONSTRAINT bassins_versants_fk_id_projet_corrige_key UNIQUE (fk_id_projet, corrige);


-- bassins_versants bassins_versants_pkey
ALTER TABLE ONLY desimper.bassins_versants
    ADD CONSTRAINT bassins_versants_pkey PRIMARY KEY (id);


-- communes communes_code_insee_key
ALTER TABLE ONLY desimper.communes
    ADD CONSTRAINT communes_code_insee_key UNIQUE (code_insee);


-- communes communes_pkey
ALTER TABLE ONLY desimper.communes
    ADD CONSTRAINT communes_pkey PRIMARY KEY (id);


-- contextes_projets contextes_projets_pkey
ALTER TABLE ONLY desimper.contextes_projets
    ADD CONSTRAINT contextes_projets_pkey PRIMARY KEY (id);


-- documentation documentation_pkey
ALTER TABLE ONLY desimper.documentation
    ADD CONSTRAINT documentation_pkey PRIMARY KEY (id);


-- fleches_ecoulement fleches_ecoulement_pkey
ALTER TABLE ONLY desimper.fleches_ecoulement
    ADD CONSTRAINT fleches_ecoulement_pkey PRIMARY KEY (id);


-- hydro_bv_amont hydro_bv_amont_pkey
ALTER TABLE ONLY desimper.hydro_bv_amont
    ADD CONSTRAINT hydro_bv_amont_pkey PRIMARY KEY (id);


-- hydro_codes_d8 hydro_codes_d8_pkey
ALTER TABLE ONLY desimper.hydro_codes_d8
    ADD CONSTRAINT hydro_codes_d8_pkey PRIMARY KEY (code);


-- hydro_noeuds hydro_noeuds_pkey
ALTER TABLE ONLY desimper.hydro_noeuds
    ADD CONSTRAINT hydro_noeuds_pkey PRIMARY KEY (id);


-- lignes_ecoulement lignes_ecoulement_pkey
ALTER TABLE ONLY desimper.lignes_ecoulement
    ADD CONSTRAINT lignes_ecoulement_pkey PRIMARY KEY (id);


-- liste_contextes liste_contextes_code_key
ALTER TABLE ONLY desimper.liste_contextes
    ADD CONSTRAINT liste_contextes_code_key UNIQUE (code);


-- liste_contextes liste_contextes_libelle_key
ALTER TABLE ONLY desimper.liste_contextes
    ADD CONSTRAINT liste_contextes_libelle_key UNIQUE (libelle);


-- liste_contextes liste_contextes_pkey
ALTER TABLE ONLY desimper.liste_contextes
    ADD CONSTRAINT liste_contextes_pkey PRIMARY KEY (id);


-- liste_contextes liste_contextes_table_name_key
ALTER TABLE ONLY desimper.liste_contextes
    ADD CONSTRAINT liste_contextes_table_name_key UNIQUE (nom_table);


-- nomenclature_destinations nomenclature_destinations_code_key
ALTER TABLE ONLY desimper.nomenclature_destinations
    ADD CONSTRAINT nomenclature_destinations_code_key UNIQUE (code);


-- nomenclature_destinations nomenclature_destinations_libelle_key
ALTER TABLE ONLY desimper.nomenclature_destinations
    ADD CONSTRAINT nomenclature_destinations_libelle_key UNIQUE (libelle);


-- nomenclature_destinations nomenclature_destinations_pkey
ALTER TABLE ONLY desimper.nomenclature_destinations
    ADD CONSTRAINT nomenclature_destinations_pkey PRIMARY KEY (id);


-- nomenclature_hypotheses_permeabilite nomenclature_hypotheses_permeabilite_code_key
ALTER TABLE ONLY desimper.nomenclature_hypotheses_permeabilite
    ADD CONSTRAINT nomenclature_hypotheses_permeabilite_code_key UNIQUE (code);


-- nomenclature_hypotheses_permeabilite nomenclature_hypotheses_permeabilite_pkey
ALTER TABLE ONLY desimper.nomenclature_hypotheses_permeabilite
    ADD CONSTRAINT nomenclature_hypotheses_permeabilite_pkey PRIMARY KEY (id);


-- nomenclature_montana nomenclature_montana_pkey
ALTER TABLE ONLY desimper.nomenclature_montana
    ADD CONSTRAINT nomenclature_montana_pkey PRIMARY KEY (id);


-- nomenclature_montana nomenclature_montana_secteur_periode_debut_key
ALTER TABLE ONLY desimper.nomenclature_montana
    ADD CONSTRAINT nomenclature_montana_secteur_periode_debut_key UNIQUE (fk_id_secteur_hydrologique, periode_retour, debut_duree_pluie);


-- nomenclature_pollution nomenclature_pollution_code_key
ALTER TABLE ONLY desimper.nomenclature_pollution
    ADD CONSTRAINT nomenclature_pollution_code_key UNIQUE (code);


-- nomenclature_pollution nomenclature_pollution_libelle_key
ALTER TABLE ONLY desimper.nomenclature_pollution
    ADD CONSTRAINT nomenclature_pollution_libelle_key UNIQUE (libelle);


-- nomenclature_pollution nomenclature_pollution_pkey
ALTER TABLE ONLY desimper.nomenclature_pollution
    ADD CONSTRAINT nomenclature_pollution_pkey PRIMARY KEY (id);


-- nomenclature_revetements nomenclature_revetements_code_key
ALTER TABLE ONLY desimper.nomenclature_revetements
    ADD CONSTRAINT nomenclature_revetements_code_key UNIQUE (code);


-- nomenclature_revetements nomenclature_revetements_libelle_key
ALTER TABLE ONLY desimper.nomenclature_revetements
    ADD CONSTRAINT nomenclature_revetements_libelle_key UNIQUE (libelle);


-- nomenclature_revetements nomenclature_revetements_pkey
ALTER TABLE ONLY desimper.nomenclature_revetements
    ADD CONSTRAINT nomenclature_revetements_pkey PRIMARY KEY (id);


-- nomenclature_type_projet nomenclature_type_projet_code_key
ALTER TABLE ONLY desimper.nomenclature_type_projet
    ADD CONSTRAINT nomenclature_type_projet_code_key UNIQUE (code);


-- nomenclature_type_projet nomenclature_type_projet_libelle_key
ALTER TABLE ONLY desimper.nomenclature_type_projet
    ADD CONSTRAINT nomenclature_type_projet_libelle_key UNIQUE (libelle);


-- nomenclature_type_projet nomenclature_type_projet_pkey
ALTER TABLE ONLY desimper.nomenclature_type_projet
    ADD CONSTRAINT nomenclature_type_projet_pkey PRIMARY KEY (id);


-- nomenclature_usages_surface nomenclature_usages_surface_code_key
ALTER TABLE ONLY desimper.nomenclature_usages_surface
    ADD CONSTRAINT nomenclature_usages_surface_code_key UNIQUE (code);


-- nomenclature_usages_surface nomenclature_usages_surface_libelle_key
ALTER TABLE ONLY desimper.nomenclature_usages_surface
    ADD CONSTRAINT nomenclature_usages_surface_libelle_key UNIQUE (libelle);


-- nomenclature_usages_surface nomenclature_usages_surface_pkey
ALTER TABLE ONLY desimper.nomenclature_usages_surface
    ADD CONSTRAINT nomenclature_usages_surface_pkey PRIMARY KEY (id);


-- nomenclature_vigilance nomenclature_vigilance_code_key
ALTER TABLE ONLY desimper.nomenclature_vigilance
    ADD CONSTRAINT nomenclature_vigilance_code_key UNIQUE (code);


-- nomenclature_vigilance nomenclature_vigilance_pkey
ALTER TABLE ONLY desimper.nomenclature_vigilance
    ADD CONSTRAINT nomenclature_vigilance_pkey PRIMARY KEY (id);


-- projets projets_libelle_key
ALTER TABLE ONLY desimper.projets
    ADD CONSTRAINT projets_libelle_key UNIQUE (libelle);


-- projets projets_pkey
ALTER TABLE ONLY desimper.projets
    ADD CONSTRAINT projets_pkey PRIMARY KEY (id);


-- raster_d8 raster_d8_pkey
ALTER TABLE ONLY desimper.raster_d8
    ADD CONSTRAINT raster_d8_pkey PRIMARY KEY (rid);


-- raster_mnt raster_mnt_pkey
ALTER TABLE ONLY desimper.raster_mnt
    ADD CONSTRAINT raster_mnt_pkey PRIMARY KEY (rid);


-- resultats_pluie_surface_stockage resultats_pluie_surface_stockage_pkey
ALTER TABLE ONLY desimper.resultats_pluie_surface_stockage
    ADD CONSTRAINT resultats_pluie_surface_stockage_pkey PRIMARY KEY (id);


-- resultats_pluie_surface_stockage resultats_pluie_surface_stockage_surface_periode_key
ALTER TABLE ONLY desimper.resultats_pluie_surface_stockage
    ADD CONSTRAINT resultats_pluie_surface_stockage_surface_periode_key UNIQUE (fk_id_surface_stockage, periode_retour);


-- secteurs_hydrologiques secteurs_hydrologiques_code_key
ALTER TABLE ONLY desimper.secteurs_hydrologiques
    ADD CONSTRAINT secteurs_hydrologiques_code_key UNIQUE (code);


-- secteurs_hydrologiques secteurs_hydrologiques_pkey
ALTER TABLE ONLY desimper.secteurs_hydrologiques
    ADD CONSTRAINT secteurs_hydrologiques_pkey PRIMARY KEY (id);


-- surfaces_actives surfaces_actives_pkey
ALTER TABLE ONLY desimper.surfaces_actives
    ADD CONSTRAINT surfaces_actives_pkey PRIMARY KEY (id);


-- surfaces_projet surfaces_projet_pkey
ALTER TABLE ONLY desimper.surfaces_projet
    ADD CONSTRAINT surfaces_projet_pkey PRIMARY KEY (id);


-- variantes variantes_pkey
ALTER TABLE ONLY desimper.variantes
    ADD CONSTRAINT variantes_pkey PRIMARY KEY (id);


-- vigilance vigilance_pkey
ALTER TABLE ONLY desimper.vigilance
    ADD CONSTRAINT vigilance_pkey PRIMARY KEY (id);


-- bassins_apport_automatique bassins_apport_automatique_fk_id_surface_fkey
ALTER TABLE ONLY desimper.bassins_apport_automatique
    ADD CONSTRAINT bassins_apport_automatique_fk_id_surface_fkey FOREIGN KEY (fk_id_surface) REFERENCES desimper.surfaces_projet(id) ON DELETE CASCADE;


-- bassins_apport_automatique bassins_apport_automatique_fk_id_variante_fkey
ALTER TABLE ONLY desimper.bassins_apport_automatique
    ADD CONSTRAINT bassins_apport_automatique_fk_id_variante_fkey FOREIGN KEY (fk_id_variante) REFERENCES desimper.variantes(id) ON DELETE CASCADE;


-- bassins_apport_externes bassins_apport_externes_fk_id_surface_fkey
ALTER TABLE ONLY desimper.bassins_apport_externes
    ADD CONSTRAINT bassins_apport_externes_fk_id_surface_fkey FOREIGN KEY (fk_id_surface) REFERENCES desimper.surfaces_projet(id) ON DELETE CASCADE;


-- bassins_apport_externes bassins_apport_externes_fk_revetements_fkey
ALTER TABLE ONLY desimper.bassins_apport_externes
    ADD CONSTRAINT bassins_apport_externes_fk_revetements_fkey FOREIGN KEY (fk_revetements) REFERENCES desimper.nomenclature_revetements(code);


-- bassins_apport bassins_apport_fk_id_surface_fkey
ALTER TABLE ONLY desimper.bassins_apport
    ADD CONSTRAINT bassins_apport_fk_id_surface_fkey FOREIGN KEY (fk_id_surface) REFERENCES desimper.surfaces_projet(id) ON DELETE CASCADE;


-- bassins_versants bassins_versants_fk_id_projet_fkey
ALTER TABLE ONLY desimper.bassins_versants
    ADD CONSTRAINT bassins_versants_fk_id_projet_fkey FOREIGN KEY (fk_id_projet) REFERENCES desimper.projets(id) ON DELETE CASCADE;


-- projets fk_commune_principale
ALTER TABLE ONLY desimper.projets
    ADD CONSTRAINT fk_commune_principale FOREIGN KEY (fk_commune_principale) REFERENCES desimper.communes(code_insee);


-- projets fk_destination
ALTER TABLE ONLY desimper.projets
    ADD CONSTRAINT fk_destination FOREIGN KEY (fk_destination) REFERENCES desimper.nomenclature_destinations(code);


-- variantes fk_hypothese_permeabilite
ALTER TABLE ONLY desimper.variantes
    ADD CONSTRAINT fk_hypothese_permeabilite FOREIGN KEY (hypothese_permeabilite) REFERENCES desimper.nomenclature_hypotheses_permeabilite(code);


-- contextes_projets fk_id_projet
ALTER TABLE ONLY desimper.contextes_projets
    ADD CONSTRAINT fk_id_projet FOREIGN KEY (fk_id_projet) REFERENCES desimper.projets(id) ON DELETE CASCADE;


-- projets fk_pollution
ALTER TABLE ONLY desimper.projets
    ADD CONSTRAINT fk_pollution FOREIGN KEY (fk_pollution) REFERENCES desimper.nomenclature_pollution(code);


-- surfaces_projet fk_projet_surface_revetements
ALTER TABLE ONLY desimper.surfaces_projet
    ADD CONSTRAINT fk_projet_surface_revetements FOREIGN KEY (fk_revetements) REFERENCES desimper.nomenclature_revetements(code);


-- surfaces_projet fk_projet_surface_usages_surface
ALTER TABLE ONLY desimper.surfaces_projet
    ADD CONSTRAINT fk_projet_surface_usages_surface FOREIGN KEY (fk_usages_surface) REFERENCES desimper.nomenclature_usages_surface(code);


-- surfaces_projet fk_projet_surfaces_projet
ALTER TABLE ONLY desimper.surfaces_projet
    ADD CONSTRAINT fk_projet_surfaces_projet FOREIGN KEY (fk_id_projet) REFERENCES desimper.projets(id) ON DELETE CASCADE;


-- variantes fk_projet_variantes
ALTER TABLE ONLY desimper.variantes
    ADD CONSTRAINT fk_projet_variantes FOREIGN KEY (fk_id_projet) REFERENCES desimper.projets(id) ON DELETE CASCADE;


-- projets fk_type_projet
ALTER TABLE ONLY desimper.projets
    ADD CONSTRAINT fk_type_projet FOREIGN KEY (fk_type_projet) REFERENCES desimper.nomenclature_type_projet(code);


-- surfaces_projet fk_variante_surfaces_projet
ALTER TABLE ONLY desimper.surfaces_projet
    ADD CONSTRAINT fk_variante_surfaces_projet FOREIGN KEY (fk_id_variante) REFERENCES desimper.variantes(id) ON DELETE CASCADE;


-- fleches_ecoulement fleches_ecoulement_fk_id_projet_fkey
ALTER TABLE ONLY desimper.fleches_ecoulement
    ADD CONSTRAINT fleches_ecoulement_fk_id_projet_fkey FOREIGN KEY (fk_id_projet) REFERENCES desimper.projets(id) ON DELETE CASCADE;


-- lignes_ecoulement lignes_ecoulement_fk_id_projet_fkey
ALTER TABLE ONLY desimper.lignes_ecoulement
    ADD CONSTRAINT lignes_ecoulement_fk_id_projet_fkey FOREIGN KEY (fk_id_projet) REFERENCES desimper.projets(id) ON DELETE CASCADE;


-- projets projets_fk_id_secteur_hydrologique_fkey
ALTER TABLE ONLY desimper.projets
    ADD CONSTRAINT projets_fk_id_secteur_hydrologique_fkey FOREIGN KEY (fk_id_secteur_hydrologique) REFERENCES desimper.secteurs_hydrologiques(id);


-- resultats_pluie_surface_stockage resultats_pluie_surface_stockage_fk_id_surface_stockage_fkey
ALTER TABLE ONLY desimper.resultats_pluie_surface_stockage
    ADD CONSTRAINT resultats_pluie_surface_stockage_fk_id_surface_stockage_fkey FOREIGN KEY (fk_id_surface_stockage) REFERENCES desimper.surfaces_projet(id) ON DELETE CASCADE;


-- surfaces_actives surfaces_actives_fk_id_bassin_apport_fkey
ALTER TABLE ONLY desimper.surfaces_actives
    ADD CONSTRAINT surfaces_actives_fk_id_bassin_apport_fkey FOREIGN KEY (fk_id_bassin_apport) REFERENCES desimper.bassins_apport(id) ON DELETE CASCADE;


-- surfaces_actives surfaces_actives_fk_id_surface_fkey
ALTER TABLE ONLY desimper.surfaces_actives
    ADD CONSTRAINT surfaces_actives_fk_id_surface_fkey FOREIGN KEY (fk_id_surface) REFERENCES desimper.surfaces_projet(id) ON DELETE CASCADE;


-- vigilance vigilance_fk_id_surface_fkey
ALTER TABLE ONLY desimper.vigilance
    ADD CONSTRAINT vigilance_fk_id_surface_fkey FOREIGN KEY (fk_id_surface) REFERENCES desimper.surfaces_projet(id) ON DELETE CASCADE;


-- vigilance vigilance_fk_id_variante_fkey
ALTER TABLE ONLY desimper.vigilance
    ADD CONSTRAINT vigilance_fk_id_variante_fkey FOREIGN KEY (fk_id_variante) REFERENCES desimper.variantes(id) ON DELETE CASCADE;


-- vigilance vigilance_fk_vigilance_fkey
ALTER TABLE ONLY desimper.vigilance
    ADD CONSTRAINT vigilance_fk_vigilance_fkey FOREIGN KEY (fk_vigilance) REFERENCES desimper.nomenclature_vigilance(code);


--
-- PostgreSQL database dump complete
--



