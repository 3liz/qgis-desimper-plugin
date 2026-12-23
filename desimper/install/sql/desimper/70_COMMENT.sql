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

-- FUNCTION aa_before_insert_or_update()
COMMENT ON FUNCTION desimper.aa_before_insert_or_update() IS 'Met automatiquement à jour les champs suivants : cree_le, modifie_le, geom, commune_principale, fk_id_secteur_hydrologique, surface_m.
Pour les variantes, déduit la perméabilité (permeabilite) du choix de l''utilisateur (hypothese_permeabilite) : valeur de l''hypothèse dans nomenclature_hypotheses_permeabilite, ou valeur saisie (permeabilite_utilisateur) pour le choix AUTRE ; sans choix, la perméabilité envoyée est conservée. La valeur saisie est vidée quand le choix n''est pas AUTRE.
Pour les surfaces et les bassins d''apport, applique aussi les règles de topologie :
- la partie de la géométrie en dehors du projet est découpée (erreur si la géométrie est entièrement en dehors) ;
- la partie de la géométrie qui recouvre d''autres objets du même type dans la même variante est découpée ; ces objets voisins ne sont pas modifiés (erreur s''il ne reste rien) ;
- un bassin d''apport est aussi découpé par les surfaces de stockage de sa variante (est_stockage, ou sa propre surface de stockage), déjà comptées dans la surface active par compute_storage_height().
Pour les bassins d''apport externes, la partie de la géométrie à l''intérieur du projet est découpée (erreur si la géométrie est entièrement à l''intérieur) : elle est déjà comptée par les bassins d''apport. La partie qui recouvre d''autres bassins d''apport externes de la même variante est aussi découpée (erreur s''il ne reste rien).
La géométrie découpée est réaccrochée sur la grille de 5 cm et surface_m est recalculée.
Ces règles ne sont appliquées que si la géométrie ou l''objet parent (variante, surface de stockage) a changé.';


-- FUNCTION calculer_bassin_apport_automatique(id_surface integer)
COMMENT ON FUNCTION desimper.calculer_bassin_apport_automatique(id_surface integer) IS 'Calcule (ou recalcule) le bassin d''apport automatique d''une surface de stockage : son bassin versant réel, surface de stockage incluse (desimper.hydro_bassin_polygone(), non simplifié). L''enregistre dans bassins_apport_automatique et le renvoie ; renvoie NULL et supprime l''ancien bassin s''il n''est pas calculable.
Ne vérifie ni que la surface est une surface de stockage, ni que les directions D8 sont chargées : c''est le rôle de l''appelant, desimper.calculer_vigilance_bv_ouvrage().';


-- FUNCTION calculer_bassin_versant(id_projet integer)
COMMENT ON FUNCTION desimper.calculer_bassin_versant(id_projet integer) IS 'Calcule (ou recalcule) le bassin versant automatique d''un projet avec desimper.hydro_bassin_polygone() et l''enregistre dans bassins_versants avec corrige = false.
Le bassin versant corrigé par l''utilisateur n''est pas modifié.
Renvoie le bassin versant en GeoJSON (FeatureCollection).';


-- FUNCTION calculer_ecoulements(id_projet integer, pas_fleches double precision, espacement_lignes double precision, marge_lignes double precision)
COMMENT ON FUNCTION desimper.calculer_ecoulements(id_projet integer, pas_fleches double precision, espacement_lignes double precision, marge_lignes double precision) IS 'Calcule (ou recalcule) les flèches et les lignes d''écoulement d''un projet avec desimper.hydro_fleches_ecoulement() et desimper.hydro_lignes_ecoulement(), et les enregistre dans fleches_ecoulement et lignes_ecoulement.
Paramètres : taille des mailles des flèches (m), espacement des départs des lignes (m), prolongement des lignes au-delà du projet (m).
Renvoie le nombre de flèches et de lignes enregistrées.';


-- FUNCTION calculer_vigilance_bv_ouvrage(id_surface integer, methode text, recalculer_bassin boolean)
COMMENT ON FUNCTION desimper.calculer_vigilance_bv_ouvrage(id_surface integer, methode text, recalculer_bassin boolean) IS 'Recalcule le point de vigilance BV_OUVRAGE d''une surface de stockage : calcule la part (en %) de ses bassins d''apport (internes et externes, surface de stockage exclue) dont l''eau ne s''écoule pas vers elle d''après les directions D8 de la topographie actuelle. Un point est créé si cette part dépasse 20 %.
Enregistre aussi, quelle que soit la méthode et même sans bassin d''apport dessiné, le bassin d''apport automatique de la surface (son bassin versant réel, desimper.calculer_bassin_apport_automatique()). Avec recalculer_bassin = false (triggers des bassins d''apport), le bassin automatique déjà enregistré est réutilisé, car il ne dépend que de la géométrie de la surface ; il est calculé s''il n''y en a pas encore.
Deux méthodes, au choix du paramètre methode :
- bassin_versant (par défaut, utilisée par les triggers) : part des bassins d''apport hors du bassin versant réel de la surface de stockage (son bassin d''apport automatique), surface de stockage retirée des deux côtés ;
- echanges : part des bassins d''apport dont l''eau sort vers l''extérieur au premier pas hors d''eux (desimper.hydro_echanges_surfaces()). L''eau qui sort puis revient dans les bassins d''apport y est comptée comme ne s''écoulant pas vers la surface de stockage.
L''ancien point de la surface est supprimé. Aucun point n''est créé si la surface n''est pas une surface de stockage, si elle n''a pas de bassin d''apport ou s''il n''y a pas de directions D8 ; dans le premier et le dernier cas, le bassin d''apport automatique est aussi supprimé. Une méthode inconnue renvoie une erreur sans toucher au point ni au bassin automatique.';


-- FUNCTION calculer_vigilance_pente(id_surface integer)
COMMENT ON FUNCTION desimper.calculer_vigilance_pente(id_surface integer) IS 'Recalcule les points de vigilance de pente d''une surface de stockage, à partir de la pente sous la surface (centile 90, desimper.hydro_pente()) : PENTE_2_5 si elle est comprise entre 2 et 5 %, PENTE_SUP_5 si elle dépasse 5 %.
Les anciens points de pente de la surface sont supprimés. Aucun point n''est créé si la surface n''est pas une surface de stockage ou s''il n''y a pas de MNT sous elle.';


-- FUNCTION compute_storage_height(id_surface_stockage integer)
COMMENT ON FUNCTION desimper.compute_storage_height(id_surface_stockage integer) IS 'Calcule par la méthode des pluies, pour chaque période de retour du secteur hydrologique du projet, la hauteur maximale à stocker (mm) sur une surface de stockage, et la durée de pluie (min) pour l''atteindre, et les enregistre dans la table resultats_pluie_surface_stockage.
La surface active est la somme des surfaces actives de tous ses bassins d''apport (surface x coefficient de ruissellement) et de ses bassins d''apport externes (surface x coefficient de ruissellement de leur revêtement), plus la surface de stockage elle-même avec un coefficient de 1.';


-- FUNCTION creer_bassin_versant_corrige(id_projet integer)
COMMENT ON FUNCTION desimper.creer_bassin_versant_corrige(id_projet integer) IS 'Crée le bassin versant corrigé (corrige = true) d''un projet en copiant son bassin versant automatique.
Ne fait rien s''il existe déjà.
Renvoie l''identifiant du bassin versant corrigé.';


-- FUNCTION detecter_vigilance()
COMMENT ON FUNCTION desimper.detecter_vigilance() IS 'Fonction trigger qui recalcule les points de vigilance d''une surface de stockage : la pente et les bassins versants quand la géométrie de la surface ou son caractère de stockage change (desimper.calculer_vigilance_pente(), desimper.calculer_vigilance_bv_ouvrage(), qui recalcule aussi son bassin d''apport automatique), les bassins versants quand ses bassins d''apport (internes ou externes) changent (desimper.calculer_vigilance_bv_ouvrage(), en réutilisant le bassin d''apport automatique enregistré), le coefficient de concentration quand les résultats de la méthode des pluies changent (desimper.lire_coef_concentration()).';


-- FUNCTION dupliquer_variante(id_variante integer, nouveau_libelle text, login_utilisateur text)
COMMENT ON FUNCTION desimper.dupliquer_variante(id_variante integer, nouveau_libelle text, login_utilisateur text) IS 'Duplique une variante dans le même projet, avec ses surfaces, ses bassins d''apport et ses bassins d''apport externes.
Les surfaces actives et les résultats de la méthode des pluies ne sont pas copiés : ils sont recalculés par les triggers.
Le libellé de la nouvelle variante est obligatoire.
Renvoie l''identifiant de la nouvelle variante.';


-- FUNCTION fill_contextes_projets(id_projet integer)
COMMENT ON FUNCTION desimper.fill_contextes_projets(id_projet integer) IS 'Ajoute à la table contextes_projets les contextes qui intersectent le projet';


-- FUNCTION fill_surfaces_actives(id_bassin_apport integer)
COMMENT ON FUNCTION desimper.fill_surfaces_actives(id_bassin_apport integer) IS 'Fonction pour (re)calculer les surfaces actives d''un bassin d''apport : les surfaces de la variante du bassin d''apport sont découpées par ce bassin d''apport';


-- FUNCTION hydro_bassin_point(p_point geometry, p_rayon double precision)
COMMENT ON FUNCTION desimper.hydro_bassin_point(p_point geometry, p_rayon double precision) IS 'Bassin versant d''un point, recalé sur le réseau dans le rayon p_rayon (m) : remontée fine cellule par cellule dans son bassin élémentaire, unie aux bassins amont reconstruits.';


-- FUNCTION hydro_bassin_polygone(p_poly geometry, p_simplifier double precision)
COMMENT ON FUNCTION desimper.hydro_bassin_polygone(p_poly geometry, p_simplifier double precision) IS 'Bassin contributif d''un polygone de projet, polygone inclus : une remontée par bassin élémentaire, depuis tous les exutoires du polygone. Simplifié avec la tolérance p_simplifier (m).';


-- FUNCTION hydro_bassin_versant(p_points geometry, p_rayon double precision, p_simplifier double precision)
COMMENT ON FUNCTION desimper.hydro_bassin_versant(p_points geometry, p_rayon double precision, p_simplifier double precision) IS 'Bassin versant unique d''un point ou d''un multipoint, simplifié avec la tolérance p_simplifier (m).';


-- FUNCTION hydro_bassins_par_point(p_points geometry, p_rayon double precision)
COMMENT ON FUNCTION desimper.hydro_bassins_par_point(p_points geometry, p_rayon double precision) IS 'Un bassin versant par point d''un multipoint.';


-- FUNCTION hydro_echanges_surfaces(p_ids text[], p_geoms geometry[])
COMMENT ON FUNCTION desimper.hydro_echanges_surfaces(p_ids text[], p_geoms geometry[]) IS 'Échanges d''eau entre des surfaces, d''après les directions D8 (raster_d8) : pour chaque surface source, les surfaces cibles vers lesquelles son eau s''écoule (''extérieur'' si elle sort de toutes les surfaces), avec un passage par groupe de cellules de sortie contiguës (numérotés par surface drainée décroissante), la surface drainée par ce passage (m²), son nombre de cellules de sortie et leurs points.
Une cellule commune à plusieurs surfaces n''est gardée que dans la première de la liste.
Utilisée seulement par la méthode echanges de desimper.calculer_vigilance_bv_ouvrage().';


-- FUNCTION hydro_elements_amont(p_departs bigint[], p_ouvrir boolean)
COMMENT ON FUNCTION desimper.hydro_elements_amont(p_departs bigint[], p_ouvrir boolean) IS 'Morceaux du bassin amont d''un ensemble de nœuds : polygone élémentaire des nœuds non précalculés, bassin amont stocké des nœuds précalculés (où la remontée s''arrête). p_ouvrir = true développe toujours les nœuds de départ.';


-- FUNCTION hydro_fleches_ecoulement(p_poly geometry, p_pas double precision)
COMMENT ON FUNCTION desimper.hydro_fleches_ecoulement(p_poly geometry, p_pas double precision) IS 'Flèches d''écoulement d''un polygone : direction moyenne de l''écoulement D8 (angle en degrés depuis le nord, sens horaire) et cohérence des directions, par maille de p_pas mètres.';


-- FUNCTION hydro_lignes_ecoulement(p_poly geometry, p_espacement double precision, p_marge double precision)
COMMENT ON FUNCTION desimper.hydro_lignes_ecoulement(p_poly geometry, p_espacement double precision, p_marge double precision) IS 'Lignes d''écoulement tracées de cellule en cellule depuis des départs espacés de p_espacement mètres dans le polygone, jusqu''à la sortie du polygone élargi de p_marge mètres.';


-- FUNCTION hydro_pente(p_poly geometry, schema_mnt text, table_mnt text, p_centile double precision)
COMMENT ON FUNCTION desimper.hydro_pente(p_poly geometry, schema_mnt text, table_mnt text, p_centile double precision) IS 'Renvoie la pente (en %) sous un polygone : le centile p_centile (0.9 par défaut) des pentes des pixels du polygone, calculées avec ST_Slope sur le MNT de la table schema_mnt.table_mnt passée en paramètre.
Le centile 90 plutôt que la moyenne, qui diluerait une partie pentue du polygone, ou que le maximum, sensible aux pixels isolés : une pente doit couvrir au moins 10 % du polygone pour être prise en compte. p_centile = 1 donne le maximum.
Le MNT est lu avec une marge de 2 m autour du polygone, pour que la pente des pixels du bord soit calculée avec leurs voisins.
Si le polygone est plus petit qu''un pixel, renvoie la pente du pixel situé sous un point intérieur au polygone.
Renvoie NULL s''il n''y a pas de MNT sous le polygone.';


-- FUNCTION hydro_pixels(r raster)
COMMENT ON FUNCTION desimper.hydro_pixels(r raster) IS 'Pixels d''une tuile (ou d''un extrait de tuile) du raster D8, avec leur identifiant global de cellule (lig * ncols + col), leur ligne, leur colonne et leur valeur.';


-- FUNCTION hydro_remontee(p_zone geometry, p_noeud bigint, p_departs bigint[], p_sur_cours boolean)
COMMENT ON FUNCTION desimper.hydro_remontee(p_zone geometry, p_noeud bigint, p_departs bigint[], p_sur_cours boolean) IS 'Remontée multi-départs dans une zone (un nœud, ou une fenêtre hors nœud), unie aux bassins amont des nœuds qui s''y jettent.';


-- FUNCTION import_data_from_temporary_tables(temp_schema text, temp_table text, label_field text, value_field text, unique_id_field text, code_context text)
COMMENT ON FUNCTION desimper.import_data_from_temporary_tables(temp_schema text, temp_table text, label_field text, value_field text, unique_id_field text, code_context text) IS 'Import data from temporary tables into schema and table defined in desimper.liste_contextes';


-- FUNCTION is_given_type(s text, t text)
COMMENT ON FUNCTION desimper.is_given_type(s text, t text) IS ' Teste si la valeur d''un champ correspond au type donné. 
Retourne vrai s''il est possible de caster la valeur dans le type donné attendu.
Valeurs vides et NULL sont toujours considérées valides. 
Si le type n''est pas supporté, la valeur est considérée invalide.';


-- FUNCTION lire_coef_concentration(id_surface integer)
COMMENT ON FUNCTION desimper.lire_coef_concentration(id_surface integer) IS 'Lit le coefficient de concentration d''une surface de stockage dans resultats_pluie_surface_stockage, et recalcule son point de vigilance COEF_CONCENTRATION : un point est créé si le coefficient dépasse 4.
Le point précédent de la surface est supprimé.';


-- FUNCTION set_variantes_etat_initial()
COMMENT ON FUNCTION desimper.set_variantes_etat_initial() IS 'Fonction trigger calculant le champ etat_initial des variantes : vrai si le projet n''a pas encore de variante représentant son état initial, faux sinon.
La valeur envoyée par le client est ignorée. Elle n''est plus modifiée après la création, sauf si la variante change de projet.
Le libellé de la variante représentant l''état initial est forcé à "État initial".';


-- FUNCTION trg_after_projet_insert_or_update()
COMMENT ON FUNCTION desimper.trg_after_projet_insert_or_update() IS 'Fonction trigger permettant de mettre à jour les tables de données métier en lien avec le projet.
Appelle desimper.fill_contextes_projets() avec l''identifiant du projet.
Supprime le bassin versant automatique du projet (le bassin versant corrigé est conservé), ainsi que ses flèches et lignes d''écoulement.
Ne fait rien si la géométrie du projet n''a pas changé.';


-- FUNCTION trg_after_refresh_bassins_apport()
COMMENT ON FUNCTION desimper.trg_after_refresh_bassins_apport() IS 'Fonction trigger qui recalcule les surfaces actives des bassins d''apport et les hauteurs à stocker des surfaces de stockage concernés par la modification d''un bassin d''apport, d''un bassin d''apport externe, d''une surface, de la perméabilité d''une variante ou du secteur hydrologique d''un projet';


-- bassins_apport
COMMENT ON TABLE desimper.bassins_apport IS 'Table stockant les bassins d''apport des surfaces de stockage d''une variante';


-- bassins_apport.id
COMMENT ON COLUMN desimper.bassins_apport.id IS 'Identifiant unique du bassin d''apport';


-- bassins_apport.fk_id_surface
COMMENT ON COLUMN desimper.bassins_apport.fk_id_surface IS 'Surface de stockage associée au bassin d''apport';


-- bassins_apport.geom
COMMENT ON COLUMN desimper.bassins_apport.geom IS 'Géométrie du bassin d''apport';


-- bassins_apport.cree_le
COMMENT ON COLUMN desimper.bassins_apport.cree_le IS 'Date de création du bassin d''apport';


-- bassins_apport.modifie_le
COMMENT ON COLUMN desimper.bassins_apport.modifie_le IS 'Date de modification du bassin d''apport';


-- bassins_apport.login
COMMENT ON COLUMN desimper.bassins_apport.login IS 'Utilisateur ayant créé le bassin d''apport';


-- bassins_apport_automatique
COMMENT ON TABLE desimper.bassins_apport_automatique IS 'Table stockant le bassin d''apport automatique de chaque surface de stockage : son bassin versant réel (surface de stockage incluse), calculé d''après les directions D8 de la topographie actuelle par desimper.calculer_bassin_apport_automatique(). Il sert de repère pour dessiner les bassins d''apport et au calcul du point de vigilance BV_OUVRAGE. Rempli automatiquement par des triggers : ne pas modifier à la main.';


-- bassins_apport_automatique.id
COMMENT ON COLUMN desimper.bassins_apport_automatique.id IS 'Identifiant unique du bassin d''apport automatique';


-- bassins_apport_automatique.fk_id_surface
COMMENT ON COLUMN desimper.bassins_apport_automatique.fk_id_surface IS 'Surface de stockage dont c''est le bassin versant réel (un seul bassin par surface)';


-- bassins_apport_automatique.fk_id_variante
COMMENT ON COLUMN desimper.bassins_apport_automatique.fk_id_variante IS 'Variante de la surface de stockage, copiée pour filtrer les bassins par variante dans Lizmap';


-- bassins_apport_automatique.geom
COMMENT ON COLUMN desimper.bassins_apport_automatique.geom IS 'Géométrie du bassin d''apport automatique, surface de stockage incluse';


-- bassins_apport_automatique.surface_m
COMMENT ON COLUMN desimper.bassins_apport_automatique.surface_m IS 'Surface du bassin d''apport automatique (m²), surface de stockage incluse';


-- bassins_apport_automatique.cree_le
COMMENT ON COLUMN desimper.bassins_apport_automatique.cree_le IS 'Date de création du bassin d''apport automatique';


-- bassins_apport_automatique.modifie_le
COMMENT ON COLUMN desimper.bassins_apport_automatique.modifie_le IS 'Date du dernier calcul du bassin d''apport automatique';


-- bassins_apport_automatique.login
COMMENT ON COLUMN desimper.bassins_apport_automatique.login IS 'Utilisateur de la surface de stockage, copié depuis celle-ci';


-- bassins_apport_externes
COMMENT ON TABLE desimper.bassins_apport_externes IS 'Table stockant les bassins d''apport externes des surfaces de stockage : zones hors du projet (ou non dessinées en surfaces) dont les eaux ruissellent vers une surface de stockage. Leur surface active (surface x coefficient de ruissellement de leur revêtement) s''ajoute à celle des bassins d''apport dans la méthode des pluies.';


-- bassins_apport_externes.id
COMMENT ON COLUMN desimper.bassins_apport_externes.id IS 'Identifiant unique du bassin d''apport externe';


-- bassins_apport_externes.fk_id_surface
COMMENT ON COLUMN desimper.bassins_apport_externes.fk_id_surface IS 'Surface de stockage recevant les eaux du bassin d''apport externe';


-- bassins_apport_externes.fk_revetements
COMMENT ON COLUMN desimper.bassins_apport_externes.fk_revetements IS 'Revêtement du bassin d''apport externe, dont le coefficient de ruissellement donne sa surface active';


-- bassins_apport_externes.geom
COMMENT ON COLUMN desimper.bassins_apport_externes.geom IS 'Géométrie du bassin d''apport externe';


-- bassins_apport_externes.surface_m
COMMENT ON COLUMN desimper.bassins_apport_externes.surface_m IS 'Surface du bassin d''apport externe (m²), calculée à partir de la géométrie';


-- bassins_apport_externes.cree_le
COMMENT ON COLUMN desimper.bassins_apport_externes.cree_le IS 'Date de création du bassin d''apport externe';


-- bassins_apport_externes.modifie_le
COMMENT ON COLUMN desimper.bassins_apport_externes.modifie_le IS 'Date de modification du bassin d''apport externe';


-- bassins_apport_externes.login
COMMENT ON COLUMN desimper.bassins_apport_externes.login IS 'Utilisateur ayant créé le bassin d''apport externe';


-- bassins_versants
COMMENT ON TABLE desimper.bassins_versants IS 'Table pour stocker les bassins versants associés aux projets. Au plus 2 bassins versants par projet : celui calculé automatiquement (corrige = false) et celui corrigé par l''utilisateur (corrige = true).';


-- bassins_versants.id
COMMENT ON COLUMN desimper.bassins_versants.id IS 'Identifiant unique du bassin versant.';


-- bassins_versants.fk_id_projet
COMMENT ON COLUMN desimper.bassins_versants.fk_id_projet IS 'Projet associé au bassin versant.';


-- bassins_versants.corrige
COMMENT ON COLUMN desimper.bassins_versants.corrige IS 'Indique si le bassin versant a été corrigé par l''utilisateur.';


-- bassins_versants.geom
COMMENT ON COLUMN desimper.bassins_versants.geom IS 'Géométrie du bassin versant.';


-- bassins_versants.cree_le
COMMENT ON COLUMN desimper.bassins_versants.cree_le IS 'Date de création du bassin versant.';


-- bassins_versants.modifie_le
COMMENT ON COLUMN desimper.bassins_versants.modifie_le IS 'Date de dernière modification du bassin versant.';


-- bassins_versants.login
COMMENT ON COLUMN desimper.bassins_versants.login IS 'Login de l''utilisateur ayant modifié le bassin versant.';


-- communes
COMMENT ON TABLE desimper.communes IS 'Table des communes';


-- communes.id
COMMENT ON COLUMN desimper.communes.id IS 'Identifiant unique des communes';


-- communes.code_insee
COMMENT ON COLUMN desimper.communes.code_insee IS 'Code INSEE de la commune';


-- communes.libelle
COMMENT ON COLUMN desimper.communes.libelle IS 'Libelle de la commune';


-- communes.geom
COMMENT ON COLUMN desimper.communes.geom IS 'Polygone représentant la commune';


-- contextes_projets
COMMENT ON TABLE desimper.contextes_projets IS 'Table des contextes associés aux projets';


-- contextes_projets.id
COMMENT ON COLUMN desimper.contextes_projets.id IS 'Identifiant unique des contextes associés aux projets';


-- contextes_projets.fk_id_projet
COMMENT ON COLUMN desimper.contextes_projets.fk_id_projet IS 'Identifiant du projet';


-- contextes_projets.geom
COMMENT ON COLUMN desimper.contextes_projets.geom IS 'Polygone représentant le contexte au sein du projet';


-- contextes_projets.surface_m
COMMENT ON COLUMN desimper.contextes_projets.surface_m IS 'Surface en m² du contexte';


-- contextes_projets.login
COMMENT ON COLUMN desimper.contextes_projets.login IS 'Login de l''utilisateur qui a créé le contexte';


-- contextes_projets.indicateur
COMMENT ON COLUMN desimper.contextes_projets.indicateur IS 'Indicateur en fonction de la valeur du contexte';


-- contextes_projets.est_contrainte
COMMENT ON COLUMN desimper.contextes_projets.est_contrainte IS 'Indique si le contexte est une contrainte';


-- contextes_projets.couleur
COMMENT ON COLUMN desimper.contextes_projets.couleur IS 'Couleur de représentation du contexte';


-- documentation
COMMENT ON TABLE desimper.documentation IS 'Liste les items de documentation à présenter aux utilisateurs';


-- documentation.id
COMMENT ON COLUMN desimper.documentation.id IS 'Identifiant unique de l''item de documentation';


-- documentation.libelle
COMMENT ON COLUMN desimper.documentation.libelle IS 'Libellé (titre) de l''item, affiché aux utilisateurs';


-- documentation.description
COMMENT ON COLUMN desimper.documentation.description IS 'Description détaillée du contenu de l''item';


-- documentation.categorie
COMMENT ON COLUMN desimper.documentation.categorie IS 'Catégorie de l''item, utilisée pour regrouper la documentation';


-- documentation.document
COMMENT ON COLUMN desimper.documentation.document IS 'Chemin du document associé (fichier PDF, etc.)';


-- documentation.illustration
COMMENT ON COLUMN desimper.documentation.illustration IS 'Chemin de l''image d''illustration de l''item';


-- documentation.lien
COMMENT ON COLUMN desimper.documentation.lien IS 'Lien (URL) vers une ressource externe';


-- documentation.cree_le
COMMENT ON COLUMN desimper.documentation.cree_le IS 'Date et heure de création de l''item';


-- documentation.modifie_le
COMMENT ON COLUMN desimper.documentation.modifie_le IS 'Date et heure de dernière modification de l''item';


-- documentation.login
COMMENT ON COLUMN desimper.documentation.login IS 'Identifiant de l''utilisateur ayant créé ou modifié l''item en dernier';


-- fleches_ecoulement
COMMENT ON TABLE desimper.fleches_ecoulement IS 'Flèches d''écoulement des projets : une flèche par maille, orientée selon la direction moyenne de l''écoulement D8 des cellules de la maille. Calculées avec desimper.hydro_fleches_ecoulement().';


-- fleches_ecoulement.id
COMMENT ON COLUMN desimper.fleches_ecoulement.id IS 'Identifiant unique de la flèche.';


-- fleches_ecoulement.fk_id_projet
COMMENT ON COLUMN desimper.fleches_ecoulement.fk_id_projet IS 'Projet associé à la flèche.';


-- fleches_ecoulement.angle
COMMENT ON COLUMN desimper.fleches_ecoulement.angle IS 'Direction de l''écoulement, en degrés depuis le nord dans le sens des aiguilles d''une montre (rotation des symboles QGIS).';


-- fleches_ecoulement.coherence
COMMENT ON COLUMN desimper.fleches_ecoulement.coherence IS 'Cohérence des directions de la maille, de 0 (replat, crête) à 1 (toutes les cellules vont dans le même sens).';


-- fleches_ecoulement.nb_cellules
COMMENT ON COLUMN desimper.fleches_ecoulement.nb_cellules IS 'Nombre de cellules du MNT prises en compte dans la maille.';


-- fleches_ecoulement.geom
COMMENT ON COLUMN desimper.fleches_ecoulement.geom IS 'Centre de la maille.';


-- fleches_ecoulement.cree_le
COMMENT ON COLUMN desimper.fleches_ecoulement.cree_le IS 'Date de calcul de la flèche.';


-- hydro_bv_amont
COMMENT ON TABLE desimper.hydro_bv_amont IS 'Bassins amont précalculés des nœuds qui drainent une grande surface (hydro_noeuds.precalc).';


-- hydro_bv_amont.id
COMMENT ON COLUMN desimper.hydro_bv_amont.id IS 'Nœud dont c''est le bassin amont.';


-- hydro_bv_amont.geom
COMMENT ON COLUMN desimper.hydro_bv_amont.geom IS 'Bassin amont complet du nœud.';


-- hydro_codes_d8
COMMENT ON TABLE desimper.hydro_codes_d8 IS 'Codage des directions D8 de TauDEM : 1 = est, puis sens antihoraire jusqu''à 8 = sud-est.';


-- hydro_codes_d8.code
COMMENT ON COLUMN desimper.hydro_codes_d8.code IS 'Code de direction D8 de TauDEM.';


-- hydro_codes_d8.dl
COMMENT ON COLUMN desimper.hydro_codes_d8.dl IS 'Décalage en ligne vers la cellule aval (positif vers le bas).';


-- hydro_codes_d8.dc
COMMENT ON COLUMN desimper.hydro_codes_d8.dc IS 'Décalage en colonne vers la cellule aval (positif vers la droite).';


-- hydro_grille
COMMENT ON TABLE desimper.hydro_grille IS 'Grille du raster des directions D8 (une seule ligne). Une cellule a pour identifiant global lig * ncols + col. Ne doit jamais être recalculée en production : les identifiants de cellule stockés dans hydro_noeuds en dépendent.';


-- hydro_grille.x0
COMMENT ON COLUMN desimper.hydro_grille.x0 IS 'Abscisse du coin supérieur gauche de la grille.';


-- hydro_grille.y0
COMMENT ON COLUMN desimper.hydro_grille.y0 IS 'Ordonnée du coin supérieur gauche de la grille.';


-- hydro_grille.sx
COMMENT ON COLUMN desimper.hydro_grille.sx IS 'Taille d''une cellule en X (m).';


-- hydro_grille.sy
COMMENT ON COLUMN desimper.hydro_grille.sy IS 'Taille d''une cellule en Y (m), négative.';


-- hydro_grille.srid
COMMENT ON COLUMN desimper.hydro_grille.srid IS 'Système de coordonnées de la grille.';


-- hydro_grille.ncols
COMMENT ON COLUMN desimper.hydro_grille.ncols IS 'Nombre de colonnes de la grille.';


-- hydro_noeuds
COMMENT ON TABLE desimper.hydro_noeuds IS 'Nœuds du graphe hydrographique : un nœud par bassin élémentaire, relié à son nœud aval.';


-- hydro_noeuds.id
COMMENT ON COLUMN desimper.hydro_noeuds.id IS 'Identifiant du nœud : morceau * 1 000 000 + numéro TauDEM du bassin (WSNO).';


-- hydro_noeuds.piece
COMMENT ON COLUMN desimper.hydro_noeuds.piece IS 'Morceau de calcul TauDEM d''origine.';


-- hydro_noeuds.ds
COMMENT ON COLUMN desimper.hydro_noeuds.ds IS 'Nœud aval (NULL à l''exutoire).';


-- hydro_noeuds.entree
COMMENT ON COLUMN desimper.hydro_noeuds.entree IS 'Cellule d''entrée dans le nœud aval quand l''eau traverse une limite de morceau (NULL si le nœud arrive en tête du tronçon aval).';


-- hydro_noeuds.resolu
COMMENT ON COLUMN desimper.hydro_noeuds.resolu IS 'Nœud aval recherché (utilisé pendant la préparation).';


-- hydro_noeuds.geom
COMMENT ON COLUMN desimper.hydro_noeuds.geom IS 'Polygone du bassin élémentaire, densifié avec un sommet par mètre.';


-- hydro_noeuds.surf
COMMENT ON COLUMN desimper.hydro_noeuds.surf IS 'Surface du bassin élémentaire (m²).';


-- hydro_noeuds.surf_amont
COMMENT ON COLUMN desimper.hydro_noeuds.surf_amont IS 'Surface drainée par le nœud, bassins amont compris (m²).';


-- hydro_noeuds.precalc
COMMENT ON COLUMN desimper.hydro_noeuds.precalc IS 'Bassin amont précalculé dans hydro_bv_amont.';


-- hydro_troncons
COMMENT ON TABLE desimper.hydro_troncons IS 'Tronçons du réseau hydrographique TauDEM, utilisés pour recaler les points sur les cours d''eau.';


-- hydro_troncons.id
COMMENT ON COLUMN desimper.hydro_troncons.id IS 'Nœud (bassin élémentaire) du tronçon.';


-- hydro_troncons.piece
COMMENT ON COLUMN desimper.hydro_troncons.piece IS 'Morceau de calcul TauDEM d''origine.';


-- hydro_troncons.linkno
COMMENT ON COLUMN desimper.hydro_troncons.linkno IS 'Numéro TauDEM du tronçon dans son morceau.';


-- hydro_troncons.dslinkno
COMMENT ON COLUMN desimper.hydro_troncons.dslinkno IS 'Numéro TauDEM du tronçon aval dans le même morceau.';


-- hydro_troncons.geom
COMMENT ON COLUMN desimper.hydro_troncons.geom IS 'Tracé du tronçon.';


-- lignes_ecoulement
COMMENT ON TABLE desimper.lignes_ecoulement IS 'Lignes d''écoulement des projets : tracées de cellule en cellule selon les directions D8, depuis des points de départ régulièrement espacés, et prolongées au-delà du projet. Calculées avec desimper.hydro_lignes_ecoulement().';


-- lignes_ecoulement.id
COMMENT ON COLUMN desimper.lignes_ecoulement.id IS 'Identifiant unique de la ligne.';


-- lignes_ecoulement.fk_id_projet
COMMENT ON COLUMN desimper.lignes_ecoulement.fk_id_projet IS 'Projet associé à la ligne.';


-- lignes_ecoulement.depart
COMMENT ON COLUMN desimper.lignes_ecoulement.depart IS 'Identifiant de la cellule de départ de la ligne dans la grille hydrologique.';


-- lignes_ecoulement.longueur
COMMENT ON COLUMN desimper.lignes_ecoulement.longueur IS 'Longueur de la ligne (m).';


-- lignes_ecoulement.geom
COMMENT ON COLUMN desimper.lignes_ecoulement.geom IS 'Tracé de la ligne d''écoulement.';


-- lignes_ecoulement.cree_le
COMMENT ON COLUMN desimper.lignes_ecoulement.cree_le IS 'Date de calcul de la ligne.';


-- liste_contextes
COMMENT ON TABLE desimper.liste_contextes IS 'Table listant l''ensemble des contextes et leurs caractéristiques';


-- liste_contextes.id
COMMENT ON COLUMN desimper.liste_contextes.id IS 'Identifiant unique des contextes';


-- liste_contextes.code
COMMENT ON COLUMN desimper.liste_contextes.code IS 'Code du contexte';


-- liste_contextes.libelle
COMMENT ON COLUMN desimper.liste_contextes.libelle IS 'Libelle du contexte';


-- liste_contextes.description
COMMENT ON COLUMN desimper.liste_contextes.description IS 'Description du contexte';


-- liste_contextes.type_valeur
COMMENT ON COLUMN desimper.liste_contextes.type_valeur IS 'Type des valeurs qualifiant le contexte (integer, text...)';


-- liste_contextes.login
COMMENT ON COLUMN desimper.liste_contextes.login IS 'Login de l''utilisateur qui a créé le contexte';


-- liste_contextes.cree_le
COMMENT ON COLUMN desimper.liste_contextes.cree_le IS 'Date de création du contexte';


-- liste_contextes.modifie_le
COMMENT ON COLUMN desimper.liste_contextes.modifie_le IS 'Date de la dernière modification du contexte';


-- liste_contextes.calcul_indicateur
COMMENT ON COLUMN desimper.liste_contextes.calcul_indicateur IS 'Expression CASE/WHEN utilisé pour déterminer l''indicateur en fonction de la valeur du contexte';


-- liste_contextes.calcul_contrainte
COMMENT ON COLUMN desimper.liste_contextes.calcul_contrainte IS 'Expression CASE/WHEN utilisé pour déterminer si la valeur du contexte est une contrainte (boolean)';


-- liste_contextes.calcul_couleur
COMMENT ON COLUMN desimper.liste_contextes.calcul_couleur IS 'Expression CASE/WHEN utilisé pour déterminer la couleur de représentation du contexte en fonction de la valeur du contexte';


-- metadata
COMMENT ON TABLE desimper.metadata IS 'DO NOT DROP THIS TABLE ! Metadata of the structure (version and date). Usefull for database structure and glossary data migrations between versions';


-- nomenclature_destinations
COMMENT ON TABLE desimper.nomenclature_destinations IS 'Table des destinations';


-- nomenclature_destinations.id
COMMENT ON COLUMN desimper.nomenclature_destinations.id IS 'Identifiant unique des destinations';


-- nomenclature_destinations.code
COMMENT ON COLUMN desimper.nomenclature_destinations.code IS 'Code de la destination';


-- nomenclature_destinations.libelle
COMMENT ON COLUMN desimper.nomenclature_destinations.libelle IS 'Libellé de la destination';


-- nomenclature_hypotheses_permeabilite
COMMENT ON TABLE desimper.nomenclature_hypotheses_permeabilite IS 'Table des hypothèses de perméabilité du sol proposées pour les variantes';


-- nomenclature_hypotheses_permeabilite.id
COMMENT ON COLUMN desimper.nomenclature_hypotheses_permeabilite.id IS 'Identifiant unique de l''hypothèse de perméabilité';


-- nomenclature_hypotheses_permeabilite.code
COMMENT ON COLUMN desimper.nomenclature_hypotheses_permeabilite.code IS 'Code de l''hypothèse de perméabilité';


-- nomenclature_hypotheses_permeabilite.libelle
COMMENT ON COLUMN desimper.nomenclature_hypotheses_permeabilite.libelle IS 'Libellé de l''hypothèse de perméabilité';


-- nomenclature_hypotheses_permeabilite.permeabilite
COMMENT ON COLUMN desimper.nomenclature_hypotheses_permeabilite.permeabilite IS 'Perméabilité du sol (en m/s). Vide pour le choix AUTRE : la valeur est alors saisie dans chaque variante (variantes.permeabilite_utilisateur)';


-- nomenclature_montana
COMMENT ON TABLE desimper.nomenclature_montana IS 'Table des coefficients de Montana par secteur hydrologique, période de retour et durée de pluie';


-- nomenclature_montana.id
COMMENT ON COLUMN desimper.nomenclature_montana.id IS 'Identifiant unique du jeu de coefficients de Montana';


-- nomenclature_montana.fk_id_secteur_hydrologique
COMMENT ON COLUMN desimper.nomenclature_montana.fk_id_secteur_hydrologique IS 'Identifiant du secteur hydrologique (table secteurs_hydrologiques) auquel s''appliquent les coefficients';


-- nomenclature_montana.periode_retour
COMMENT ON COLUMN desimper.nomenclature_montana.periode_retour IS 'Période de retour de la pluie (en années)';


-- nomenclature_montana.debut_duree_pluie
COMMENT ON COLUMN desimper.nomenclature_montana.debut_duree_pluie IS 'Début de la plage de durées de pluie pour laquelle les coefficients s''appliquent (en minutes, exclu)';


-- nomenclature_montana.fin_duree_pluie
COMMENT ON COLUMN desimper.nomenclature_montana.fin_duree_pluie IS 'Fin de la plage de durées de pluie pour laquelle les coefficients s''appliquent (en minutes, inclus)';


-- nomenclature_montana.a
COMMENT ON COLUMN desimper.nomenclature_montana.a IS 'Variable a du coefficient de Montana';


-- nomenclature_montana.b
COMMENT ON COLUMN desimper.nomenclature_montana.b IS 'Variable b du coefficient de Montana';


-- nomenclature_pollution
COMMENT ON TABLE desimper.nomenclature_pollution IS 'Table des pollutions';


-- nomenclature_pollution.id
COMMENT ON COLUMN desimper.nomenclature_pollution.id IS 'Identifiant unique des pollutions';


-- nomenclature_pollution.code
COMMENT ON COLUMN desimper.nomenclature_pollution.code IS 'Code de la pollution';


-- nomenclature_pollution.libelle
COMMENT ON COLUMN desimper.nomenclature_pollution.libelle IS 'Libellé du type de pollution';


-- nomenclature_revetements
COMMENT ON TABLE desimper.nomenclature_revetements IS 'Table des revêtements';


-- nomenclature_revetements.id
COMMENT ON COLUMN desimper.nomenclature_revetements.id IS 'Identifiant unique du revêtement';


-- nomenclature_revetements.code
COMMENT ON COLUMN desimper.nomenclature_revetements.code IS 'Code du revêtement';


-- nomenclature_revetements.libelle
COMMENT ON COLUMN desimper.nomenclature_revetements.libelle IS 'Libellé du revêtement';


-- nomenclature_revetements.impermeable
COMMENT ON COLUMN desimper.nomenclature_revetements.impermeable IS 'Indique si le revêtement est imperméable (vrai) ou perméable (faux)';


-- nomenclature_revetements.coef_ruissellement
COMMENT ON COLUMN desimper.nomenclature_revetements.coef_ruissellement IS 'Coefficient de ruissellement du revêtement, utilisé pour calculer la surface active';


-- nomenclature_type_projet
COMMENT ON TABLE desimper.nomenclature_type_projet IS 'Table des types de projets';


-- nomenclature_type_projet.id
COMMENT ON COLUMN desimper.nomenclature_type_projet.id IS 'Identifiant unique des types de projets';


-- nomenclature_type_projet.code
COMMENT ON COLUMN desimper.nomenclature_type_projet.code IS 'Code du type de projet';


-- nomenclature_type_projet.libelle
COMMENT ON COLUMN desimper.nomenclature_type_projet.libelle IS 'Libellé du type de projet';


-- nomenclature_usages_surface
COMMENT ON TABLE desimper.nomenclature_usages_surface IS 'Table des usages de surface';


-- nomenclature_usages_surface.id
COMMENT ON COLUMN desimper.nomenclature_usages_surface.id IS 'Identifiant unique des usages de surface';


-- nomenclature_usages_surface.code
COMMENT ON COLUMN desimper.nomenclature_usages_surface.code IS 'Code de l''usage de la surface';


-- nomenclature_usages_surface.libelle
COMMENT ON COLUMN desimper.nomenclature_usages_surface.libelle IS 'libelle de l''usage de la surface';


-- nomenclature_vigilance
COMMENT ON TABLE desimper.nomenclature_vigilance IS 'Table des types de points de vigilance des surfaces de stockage';


-- nomenclature_vigilance.id
COMMENT ON COLUMN desimper.nomenclature_vigilance.id IS 'Identifiant du type de point de vigilance';


-- nomenclature_vigilance.code
COMMENT ON COLUMN desimper.nomenclature_vigilance.code IS 'Code du type de point de vigilance, utilisé par les fonctions de calcul';


-- nomenclature_vigilance.libelle
COMMENT ON COLUMN desimper.nomenclature_vigilance.libelle IS 'Libellé court du type de point de vigilance';


-- nomenclature_vigilance.description
COMMENT ON COLUMN desimper.nomenclature_vigilance.description IS 'Message affiché à l''utilisateur';


-- projets
COMMENT ON TABLE desimper.projets IS 'Table des projets';


-- projets.id
COMMENT ON COLUMN desimper.projets.id IS 'Identifiant unique des projets';


-- projets.libelle
COMMENT ON COLUMN desimper.projets.libelle IS 'Libellé du projet de désimpermeabilisation';


-- projets.fk_type_projet
COMMENT ON COLUMN desimper.projets.fk_type_projet IS 'Type de projet (Création, Requalification)';


-- projets.fk_destination
COMMENT ON COLUMN desimper.projets.fk_destination IS 'Destination du projet (Place, Parking...)';


-- projets.fk_pollution
COMMENT ON COLUMN desimper.projets.fk_pollution IS 'Usage susceptible de générer des pollutions (Non, Pollution chronique, Autre type de pollution)';


-- projets.fk_commune_principale
COMMENT ON COLUMN desimper.projets.fk_commune_principale IS 'Commune principale sur laquelle se trouve le projet, déterminée automatiquement. NULL si indéterminée';


-- projets.geom
COMMENT ON COLUMN desimper.projets.geom IS 'Polygone délimitant le projet';


-- projets.cree_le
COMMENT ON COLUMN desimper.projets.cree_le IS 'Date de création du projet';


-- projets.modifie_le
COMMENT ON COLUMN desimper.projets.modifie_le IS 'Date de modification du projet';


-- projets.login
COMMENT ON COLUMN desimper.projets.login IS 'Login de l''utilisateur qui a créé le contexte';


-- projets.fk_id_secteur_hydrologique
COMMENT ON COLUMN desimper.projets.fk_id_secteur_hydrologique IS 'Secteur hydrologique du projet (table secteurs_hydrologiques), qui détermine les coefficients de Montana utilisés. Calculé automatiquement à partir de la géométrie du projet';


-- raster_d8
COMMENT ON TABLE desimper.raster_d8 IS 'Directions d''écoulement D8 à 1 m (codes TauDEM), en tuiles. Chargées avec raster2pgsql -a.';


-- raster_d8.rid
COMMENT ON COLUMN desimper.raster_d8.rid IS 'Identifiant de la tuile.';


-- raster_d8.rast
COMMENT ON COLUMN desimper.raster_d8.rast IS 'Tuile du raster des directions D8.';


-- raster_mnt
COMMENT ON TABLE desimper.raster_mnt IS 'MNT à 1 m (altitudes en m) pré-traité pour remplir les trous et supprimer les artefacts.';


-- raster_mnt.rid
COMMENT ON COLUMN desimper.raster_mnt.rid IS 'Identifiant de la tuile.';


-- raster_mnt.rast
COMMENT ON COLUMN desimper.raster_mnt.rast IS 'Tuile du MNT.';


-- resultats_pluie_surface_stockage
COMMENT ON TABLE desimper.resultats_pluie_surface_stockage IS 'Table stockant les résultats du calcul de la hauteur à stocker (méthode des pluies) pour chaque surface de stockage et chaque période de retour';


-- resultats_pluie_surface_stockage.id
COMMENT ON COLUMN desimper.resultats_pluie_surface_stockage.id IS 'Identifiant unique du résultat';


-- resultats_pluie_surface_stockage.fk_id_surface_stockage
COMMENT ON COLUMN desimper.resultats_pluie_surface_stockage.fk_id_surface_stockage IS 'Surface de stockage (table surfaces_projet) pour laquelle le résultat est calculé, à partir des surfaces actives de tous ses bassins d''apport';


-- resultats_pluie_surface_stockage.periode_retour
COMMENT ON COLUMN desimper.resultats_pluie_surface_stockage.periode_retour IS 'Période de retour pour laquelle le résultat est calculé (en années)';


-- resultats_pluie_surface_stockage.hauteur_a_stocker
COMMENT ON COLUMN desimper.resultats_pluie_surface_stockage.hauteur_a_stocker IS 'Hauteur maximale à stocker sur la surface de stockage (en mm)';


-- resultats_pluie_surface_stockage.temps_pic
COMMENT ON COLUMN desimper.resultats_pluie_surface_stockage.temps_pic IS 'Durée de pluie pour atteindre la hauteur maximale à stocker (en minutes)';


-- resultats_pluie_surface_stockage.coef_concentration
COMMENT ON COLUMN desimper.resultats_pluie_surface_stockage.coef_concentration IS 'Coefficient de concentration Cc = surface active / surface de stockage, utilisé pour le calcul (identique pour toutes les périodes de retour d''une même surface de stockage)';


-- resultats_pluie_surface_stockage.temps_vidange
COMMENT ON COLUMN desimper.resultats_pluie_surface_stockage.temps_vidange IS 'Temps de vidange de la surface de stockage (en heures).';


-- secteurs_hydrologiques
COMMENT ON TABLE desimper.secteurs_hydrologiques IS 'Table des secteurs hydrologiques, utilisés pour choisir les coefficients de Montana d''un projet';


-- secteurs_hydrologiques.id
COMMENT ON COLUMN desimper.secteurs_hydrologiques.id IS 'Identifiant unique du secteur hydrologique';


-- secteurs_hydrologiques.code
COMMENT ON COLUMN desimper.secteurs_hydrologiques.code IS 'Code du secteur hydrologique';


-- secteurs_hydrologiques.libelle
COMMENT ON COLUMN desimper.secteurs_hydrologiques.libelle IS 'Libellé du secteur hydrologique';


-- secteurs_hydrologiques.geom
COMMENT ON COLUMN desimper.secteurs_hydrologiques.geom IS 'Géométrie du secteur hydrologique';


-- surfaces_actives
COMMENT ON TABLE desimper.surfaces_actives IS 'Table stockant les surfaces actives pour chaque "bassin_apport"';


-- surfaces_actives.id
COMMENT ON COLUMN desimper.surfaces_actives.id IS 'Identifiant unique de la surface active';


-- surfaces_actives.fk_id_bassin_apport
COMMENT ON COLUMN desimper.surfaces_actives.fk_id_bassin_apport IS 'Bassin d''apport associé à la surface active';


-- surfaces_actives.fk_id_surface
COMMENT ON COLUMN desimper.surfaces_actives.fk_id_surface IS 'Référence vers la surface complète dans la table "surfaces_projet"';


-- surfaces_actives.geom
COMMENT ON COLUMN desimper.surfaces_actives.geom IS 'Géométrie de la surface active';


-- surfaces_actives.surface_m
COMMENT ON COLUMN desimper.surfaces_actives.surface_m IS 'Surface en mètres carrés de la surface active';


-- surfaces_projet
COMMENT ON TABLE desimper.surfaces_projet IS 'Table des surfaces du projet';


-- surfaces_projet.id
COMMENT ON COLUMN desimper.surfaces_projet.id IS 'Identifiant unique des surfaces';


-- surfaces_projet.fk_id_projet
COMMENT ON COLUMN desimper.surfaces_projet.fk_id_projet IS 'Identifiant du projet parent';


-- surfaces_projet.fk_id_variante
COMMENT ON COLUMN desimper.surfaces_projet.fk_id_variante IS 'Identifiant de la variante du projet';


-- surfaces_projet.geom
COMMENT ON COLUMN desimper.surfaces_projet.geom IS 'Polygone représentant la surface';


-- surfaces_projet.fk_usages_surface
COMMENT ON COLUMN desimper.surfaces_projet.fk_usages_surface IS 'Usage de la surface (Trottoir, Piste cyclable...)';


-- surfaces_projet.fk_revetements
COMMENT ON COLUMN desimper.surfaces_projet.fk_revetements IS 'Revêtement de la surface';


-- surfaces_projet.cree_le
COMMENT ON COLUMN desimper.surfaces_projet.cree_le IS 'Date de création de la surface';


-- surfaces_projet.modifie_le
COMMENT ON COLUMN desimper.surfaces_projet.modifie_le IS 'Date de modification de la surface';


-- surfaces_projet.login
COMMENT ON COLUMN desimper.surfaces_projet.login IS 'Login de l''utilisateur qui a créé le contexte';


-- surfaces_projet.est_stockage
COMMENT ON COLUMN desimper.surfaces_projet.est_stockage IS 'Indique si la surface est une surface de stockage des eaux pluviales (à laquelle sont rattachés des bassins d''apport)';


-- variantes
COMMENT ON TABLE desimper.variantes IS 'Table des variantes. Une variante correspond à une "version" d''un projet';


-- variantes.id
COMMENT ON COLUMN desimper.variantes.id IS 'Identifiant unique des variantes';


-- variantes.fk_id_projet
COMMENT ON COLUMN desimper.variantes.fk_id_projet IS 'Identifiant du projet parent';


-- variantes.libelle
COMMENT ON COLUMN desimper.variantes.libelle IS 'Libellé de la variante';


-- variantes.etat_initial
COMMENT ON COLUMN desimper.variantes.etat_initial IS 'État initial de la variante. "Vrai" pour la première variante qui établit une description réelle du projet.';


-- variantes.cree_le
COMMENT ON COLUMN desimper.variantes.cree_le IS 'Date de création de la variante';


-- variantes.modifie_le
COMMENT ON COLUMN desimper.variantes.modifie_le IS 'Date de modification de la variante';


-- variantes.login
COMMENT ON COLUMN desimper.variantes.login IS 'Login de l''utilisateur qui a créé le contexte';


-- variantes.permeabilite
COMMENT ON COLUMN desimper.variantes.permeabilite IS 'Perméabilité du sol de la variante (en m/s), utilisée pour calculer la hauteur infiltrée. Remplie automatiquement à partir de hypothese_permeabilite (valeur de l''hypothèse, ou permeabilite_utilisateur pour AUTRE).';


-- variantes.hypothese_permeabilite
COMMENT ON COLUMN desimper.variantes.hypothese_permeabilite IS 'Code de l''hypothèse de perméabilité choisie (nomenclature_hypotheses_permeabilite), ou AUTRE si la valeur est saisie par l''utilisateur dans permeabilite_utilisateur. La colonne permeabilite en est déduite automatiquement.';


-- variantes.permeabilite_utilisateur
COMMENT ON COLUMN desimper.variantes.permeabilite_utilisateur IS 'Perméabilité du sol saisie par l''utilisateur (en m/s, strictement entre 0 et 1). Obligatoire quand hypothese_permeabilite vaut AUTRE, vide sinon. Elle est reportée dans la colonne permeabilite.';


-- vigilance
COMMENT ON TABLE desimper.vigilance IS 'Points de vigilance des surfaces de stockage, calculés automatiquement par des triggers (pente sous la surface, coefficient de concentration, bassins versants incohérents avec la topographie actuelle)';


-- vigilance.id
COMMENT ON COLUMN desimper.vigilance.id IS 'Identifiant du point de vigilance';


-- vigilance.fk_id_surface
COMMENT ON COLUMN desimper.vigilance.fk_id_surface IS 'Identifiant de la surface de stockage concernée';


-- vigilance.fk_vigilance
COMMENT ON COLUMN desimper.vigilance.fk_vigilance IS 'Code du type de point de vigilance (nomenclature_vigilance)';


-- vigilance.valeur
COMMENT ON COLUMN desimper.vigilance.valeur IS 'Valeur ayant déclenché le point de vigilance : pente sous la surface (centile 90, en %) ou coefficient de concentration';


-- vigilance.geom
COMMENT ON COLUMN desimper.vigilance.geom IS 'Point situé à l''intérieur de la surface de stockage';


-- vigilance.cree_le
COMMENT ON COLUMN desimper.vigilance.cree_le IS 'Date de création du point de vigilance';


-- vigilance.modifie_le
COMMENT ON COLUMN desimper.vigilance.modifie_le IS 'Date de modification du point de vigilance';


-- vigilance.login
COMMENT ON COLUMN desimper.vigilance.login IS 'Login de l''utilisateur de la surface de stockage';


-- vigilance.fk_id_variante
COMMENT ON COLUMN desimper.vigilance.fk_id_variante IS 'Identifiant de la variante de la surface de stockage (copié de la surface, pour filtrer les points par variante dans Lizmap)';


--
-- PostgreSQL database dump complete
--



