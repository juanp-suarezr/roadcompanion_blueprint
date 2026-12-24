import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../../../app/theme/app_colors.dart';
import '../../../../app/theme/app_typography.dart';
import '../../../../core/network/estela_api_client.dart';
import '../../domain/services/divipola_service.dart';
import '../../domain/services/places_directory_service.dart';

/// Pantalla **Directorio Motero / Aliados** (Recomendaciones Entremoteros).
///
/// Funciona con caché offline en `SharedPreferences`, filtros en cascada
/// **Departamento → Municipio → Categoría** (catálogo oficial DIVIPOLA + Grúa),
/// buscador instantáneo y botones de acción rápida (`Llamar`, `WhatsApp`,
/// `Abrir mapa`, `Sitio web`).
class PlacesDirectoryScreen extends StatefulWidget {
  final PlacesDirectoryService? directoryService;
  final DivipolaService? divipolaService;
  final Future<bool> Function(String url)? urlOpener;

  const PlacesDirectoryScreen({
    super.key,
    this.directoryService,
    this.divipolaService,
    this.urlOpener,
  });

  @override
  State<PlacesDirectoryScreen> createState() => _PlacesDirectoryScreenState();
}

class _PlacesDirectoryScreenState extends State<PlacesDirectoryScreen> {
  static const MethodChannel _controlChannel = MethodChannel(
    'es.estela/bridge_controls',
  );
  static const int _pageSize = 10;

  late final PlacesDirectoryService _service;
  late final DivipolaService _divipola;
  final TextEditingController _searchCtrl = TextEditingController();
  int _visiblePages = 1;
  String _lastFilterSignature = '';

  @override
  void initState() {
    super.initState();
    _service = widget.directoryService ?? PlacesDirectoryService.instance;
    _divipola = widget.divipolaService ?? DivipolaService.instance;
    _searchCtrl.text = _service.searchQuery;
    _service.addListener(_onStateChanged);
    _divipola.addListener(_onStateChanged);
    if (!_service.isInitialized) {
      unawaited(_service.initialize());
    }
    if (!_divipola.isInitialized) {
      unawaited(_divipola.initialize());
    }
  }

  void _onStateChanged() {
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    _service.removeListener(_onStateChanged);
    _divipola.removeListener(_onStateChanged);
    _searchCtrl.dispose();
    super.dispose();
  }

  Future<void> _refreshAll() async {
    await Future.wait([
      _service.refresh(),
      _divipola.refresh(),
    ]);
  }

  Future<void> _launchExternalUrl(String url, {String? fallbackCopy}) async {
    bool opened = false;
    try {
      if (widget.urlOpener != null) {
        opened = await widget.urlOpener!(url);
      } else {
        final result = await _controlChannel.invokeMethod<bool>('launchUrl', {
          'url': url,
        });
        opened = result ?? false;
      }
    } catch (_) {
      opened = false;
    }

    if (!opened && mounted) {
      final copyText = fallbackCopy ?? url;
      try {
        await Clipboard.setData(ClipboardData(text: copyText));
      } catch (_) {}
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('No se pudo abrir el enlace. Copiado: $copyText'),
          backgroundColor: AppColors.deepBlue,
        ),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final filtered = _service.filteredPlaces;
    final hasActiveFilters = _service.hasActiveFilters;
    final departments = _divipola.departments;
    final selectedDeptCode = _service.selectedDepartmentCode;
    final municipalities = _divipola.municipalitiesFor(selectedDeptCode);
    final selectedMuniCode = _service.selectedMunicipalityCode;

    final filterSignature =
        '${_service.searchQuery}|$selectedDeptCode|$selectedMuniCode|${_service.selectedCategory}';
    if (filterSignature != _lastFilterSignature) {
      _lastFilterSignature = filterSignature;
      _visiblePages = 1;
    }

    final displayedCount = (_visiblePages * _pageSize).clamp(0, filtered.length);
    final displayedPlaces = filtered.take(displayedCount).toList();
    final remainingCount = filtered.length - displayedPlaces.length;
    final hasMore = remainingCount > 0;

    final deptCounts = _service.placeCountByDepartmentCode;
    final muniCounts = _service.placeCountByMunicipalityCode;

    // Validar que el valor seleccionado exista dentro de las opciones actuales
    final validDeptValue =
        (selectedDeptCode != null &&
            departments.any((d) => d.code == selectedDeptCode))
        ? selectedDeptCode
        : null;
    final validMuniValue =
        (selectedMuniCode != null &&
            municipalities.any((m) => m.code == selectedMuniCode))
        ? selectedMuniCode
        : null;

    return Scaffold(
      backgroundColor: AppColors.nightBlue,
      appBar: AppBar(
        backgroundColor: AppColors.stormNavy,
        foregroundColor: AppColors.whiteSurface,
        elevation: 0,
        title: const Text(
          'Directorio Motero',
          style: TextStyle(fontWeight: FontWeight.w800),
        ),
        actions: [
          IconButton(
            tooltip: 'Actualizar directorio',
            icon: _service.isLoading
                ? const SizedBox(
                    width: 18,
                    height: 18,
                    child: CircularProgressIndicator(
                      strokeWidth: 2,
                      color: AppColors.cyanLuminous,
                    ),
                  )
                : const Icon(Icons.refresh_rounded),
            onPressed: _service.isLoading ? null : () => unawaited(_refreshAll()),
          ),
        ],
      ),
      body: SafeArea(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            // Buscador + filtros en cascada DIVIPOLA + categorías
            Container(
              color: AppColors.stormNavy.withValues(alpha: 0.7),
              padding: const EdgeInsets.fromLTRB(16, 12, 16, 12),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  TextField(
                    key: const Key('places_search_field'),
                    controller: _searchCtrl,
                    style: const TextStyle(color: AppColors.whiteSurface),
                    onChanged: _service.setSearchQuery,
                    decoration: InputDecoration(
                      hintText:
                          'Buscar taller, municipio, Royal Enfield, hotel...',
                      hintStyle: const TextStyle(
                        color: AppColors.secondaryTextDark,
                        fontSize: 13,
                      ),
                      prefixIcon: const Icon(
                        Icons.search_rounded,
                        color: AppColors.cyanLuminous,
                        size: 20,
                      ),
                      suffixIcon: _searchCtrl.text.isNotEmpty
                          ? IconButton(
                              tooltip: 'Limpiar búsqueda',
                              icon: const Icon(
                                Icons.close_rounded,
                                color: AppColors.silver,
                                size: 18,
                              ),
                              onPressed: () {
                                _searchCtrl.clear();
                                _service.setSearchQuery('');
                              },
                            )
                          : null,
                      filled: true,
                      fillColor: AppColors.nightBlue.withValues(alpha: 0.8),
                      contentPadding: const EdgeInsets.symmetric(
                        horizontal: 12,
                        vertical: 10,
                      ),
                      border: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(12),
                        borderSide: const BorderSide(color: Color(0xFF2B4B68)),
                      ),
                      enabledBorder: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(12),
                        borderSide: const BorderSide(color: Color(0xFF2B4B68)),
                      ),
                      focusedBorder: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(12),
                        borderSide: const BorderSide(
                          color: AppColors.cyanLuminous,
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(height: 10),

                  // Filtros en cascada DIVIPOLA: Departamento -> Municipio
                  Row(
                    children: [
                      Expanded(
                        child: _buildCascadeDropdown<String?>(
                          dropdownKey: const Key('places_department_dropdown'),
                          label: 'Departamento',
                          value: validDeptValue,
                          items: [
                            const DropdownMenuItem<String?>(
                              value: null,
                              child: Text(
                                'Todos',
                                overflow: TextOverflow.ellipsis,
                              ),
                            ),
                            ...departments.map((d) {
                              final count = deptCounts[d.code] ?? 0;
                              return DropdownMenuItem<String?>(
                                value: d.code,
                                child: Row(
                                  children: [
                                    Expanded(
                                      child: Text(
                                        d.name,
                                        overflow: TextOverflow.ellipsis,
                                      ),
                                    ),
                                    if (count > 0) ...[
                                      const SizedBox(width: 4),
                                      Text(
                                        '($count)',
                                        style: const TextStyle(
                                          color: AppColors.primaryGold,
                                          fontSize: 11,
                                          fontWeight: FontWeight.w700,
                                        ),
                                      ),
                                    ],
                                  ],
                                ),
                              );
                            }),
                          ],
                          onChanged: (code) {
                            _service.setDepartmentFilter(
                              code,
                              departmentName: _divipola.departmentNameFor(code),
                            );
                          },
                        ),
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: _buildCascadeDropdown<String?>(
                          dropdownKey: const Key('places_municipality_dropdown'),
                          label: 'Municipio',
                          value: validMuniValue,
                          items: [
                            const DropdownMenuItem<String?>(
                              value: null,
                              child: Text(
                                'Todos',
                                overflow: TextOverflow.ellipsis,
                              ),
                            ),
                            ...municipalities.map((m) {
                              final count = muniCounts[m.code] ?? 0;
                              return DropdownMenuItem<String?>(
                                value: m.code,
                                child: Row(
                                  children: [
                                    Expanded(
                                      child: Text(
                                        m.name,
                                        overflow: TextOverflow.ellipsis,
                                      ),
                                    ),
                                    if (count > 0) ...[
                                      const SizedBox(width: 4),
                                      Text(
                                        '($count)',
                                        style: const TextStyle(
                                          color: AppColors.cyanLuminous,
                                          fontSize: 11,
                                          fontWeight: FontWeight.w700,
                                        ),
                                      ),
                                    ],
                                  ],
                                ),
                              );
                            }),
                          ],
                          onChanged: (code) {
                            DivipolaMunicipality? selectedMuni;
                            if (code != null) {
                              for (final m in municipalities) {
                                if (m.code == code) {
                                  selectedMuni = m;
                                  break;
                                }
                              }
                            }
                            _service.setMunicipalityFilter(
                              code,
                              municipalityName: selectedMuni?.name,
                              departmentCode: selectedMuni?.departmentCode,
                              departmentName: _divipola.departmentNameFor(
                                selectedMuni?.departmentCode,
                              ),
                            );
                          },
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 10),

                  // Chips de categoría (incluye Grúa)
                  SizedBox(
                    height: 36,
                    child: ListView.separated(
                      key: const Key('places_category_list'),
                      scrollDirection: Axis.horizontal,
                      itemCount: PlacesDirectoryService.categoryOptions.length,
                      separatorBuilder: (_, _) => const SizedBox(width: 8),
                      itemBuilder: (context, index) {
                        const selectedChipTextColor = Color(0xFF0B1220);
                        final opt =
                            PlacesDirectoryService.categoryOptions[index];
                        final selected = _service.selectedCategory == opt.key;
                        return ChoiceChip(
                          key: ValueKey('places_cat_${opt.key ?? 'all'}'),
                          label: Text(
                            opt.label,
                            style: TextStyle(
                              fontSize: 12,
                              fontWeight: FontWeight.w800,
                              color: selected
                                  ? selectedChipTextColor
                                  : AppColors.whiteSurface,
                            ),
                          ),
                          labelStyle: TextStyle(
                            fontSize: 12,
                            fontWeight: FontWeight.w800,
                            color: selected
                                ? selectedChipTextColor
                                : AppColors.whiteSurface,
                          ),
                          checkmarkColor: selectedChipTextColor,
                          surfaceTintColor: Colors.transparent,
                          selected: selected,
                          selectedColor: AppColors.cyanLuminous,
                          backgroundColor: AppColors.surfaceNavy,
                          side: BorderSide(
                            color: selected
                                ? AppColors.cyanLuminous
                                : const Color(0xFF2B4B68),
                          ),
                          visualDensity: VisualDensity.compact,
                          onSelected: (_) =>
                              _service.setCategoryFilter(opt.key),
                        );
                      },
                    ),
                  ),
                ],
              ),
            ),

            if (_service.statusMessage != null)
              Container(
                width: double.infinity,
                color: AppColors.primaryGold.withValues(alpha: 0.14),
                padding: const EdgeInsets.symmetric(
                  horizontal: 16,
                  vertical: 8,
                ),
                child: Row(
                  children: [
                    const Icon(
                      Icons.cloud_off_rounded,
                      color: AppColors.primaryGold,
                      size: 16,
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        _service.statusMessage!,
                        style: const TextStyle(
                          color: AppColors.primaryGold,
                          fontSize: 11.5,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                  ],
                ),
              ),

            // Barra de conteo
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 10, 16, 4),
              child: Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  Expanded(
                    child: Text(
                      hasMore
                          ? 'RECOMENDACIONES ENTREMOTEROS · ${displayedPlaces.length} de ${filtered.length}'
                          : 'RECOMENDACIONES ENTREMOTEROS · ${filtered.length}',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: AppTypography.badgeLabel.copyWith(
                        color: AppColors.silver,
                        letterSpacing: 1.0,
                      ),
                    ),
                  ),
                  if (hasActiveFilters)
                    InkWell(
                      key: const Key('places_clear_filters'),
                      onTap: () {
                        _searchCtrl.clear();
                        _service.clearFilters();
                      },
                      child: const Text(
                        'Limpiar filtros',
                        style: TextStyle(
                          color: AppColors.cyanLuminous,
                          fontSize: 11.5,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ),
                ],
              ),
            ),

            // Lista principal con paginación de 10 en 10
            Expanded(
              child: _service.isLoading && _service.allPlaces.isEmpty
                  ? const Center(
                      child: CircularProgressIndicator(
                        color: AppColors.cyanLuminous,
                      ),
                    )
                  : filtered.isEmpty
                  ? _buildEmptyState(hasActiveFilters: hasActiveFilters)
                  : RefreshIndicator(
                      color: AppColors.cyanLuminous,
                      onRefresh: _refreshAll,
                      child: ListView.separated(
                        padding: const EdgeInsets.fromLTRB(16, 8, 16, 28),
                        itemCount: displayedPlaces.length + (hasMore ? 1 : 0),
                        separatorBuilder: (_, _) => const SizedBox(height: 12),
                        itemBuilder: (_, idx) {
                          if (hasMore && idx == displayedPlaces.length) {
                            return OutlinedButton.icon(
                              key: const Key('places_load_more_button'),
                              style: OutlinedButton.styleFrom(
                                foregroundColor: AppColors.cyanLuminous,
                                side: BorderSide(
                                  color: AppColors.cyanLuminous.withValues(
                                    alpha: 0.55,
                                  ),
                                ),
                                padding: const EdgeInsets.symmetric(
                                  vertical: 12,
                                ),
                                shape: RoundedRectangleBorder(
                                  borderRadius: BorderRadius.circular(12),
                                ),
                              ),
                              icon: const Icon(
                                Icons.expand_more_rounded,
                                size: 20,
                              ),
                              label: Text(
                                'Cargar más ($remainingCount restantes)',
                                style: const TextStyle(
                                  fontWeight: FontWeight.w800,
                                  fontSize: 13,
                                ),
                              ),
                              onPressed: () {
                                setState(() {
                                  _visiblePages++;
                                });
                              },
                            );
                          }
                          return _buildPlaceCard(displayedPlaces[idx]);
                        },
                      ),
                    ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildCascadeDropdown<T>({
    required Key dropdownKey,
    required String label,
    required T value,
    required List<DropdownMenuItem<T>> items,
    required ValueChanged<T?> onChanged,
  }) {
    return InputDecorator(
      decoration: InputDecoration(
        labelText: label,
        labelStyle: const TextStyle(
          color: AppColors.silver,
          fontSize: 11.5,
          fontWeight: FontWeight.w700,
        ),
        filled: true,
        fillColor: AppColors.nightBlue.withValues(alpha: 0.85),
        contentPadding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
        isDense: true,
        border: OutlineInputBorder(
          borderRadius: BorderRadius.circular(10),
          borderSide: const BorderSide(color: Color(0xFF2B4B68)),
        ),
        enabledBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(10),
          borderSide: const BorderSide(color: Color(0xFF2B4B68)),
        ),
      ),
      child: DropdownButtonHideUnderline(
        child: DropdownButton<T>(
          key: dropdownKey,
          value: value,
          isExpanded: true,
          isDense: true,
          dropdownColor: AppColors.stormNavy,
          iconEnabledColor: AppColors.cyanLuminous,
          style: const TextStyle(
            color: AppColors.whiteSurface,
            fontSize: 12.5,
            fontWeight: FontWeight.w700,
          ),
          items: items,
          onChanged: onChanged,
        ),
      ),
    );
  }

  Widget _buildEmptyState({required bool hasActiveFilters}) {
    final isGrua = _service.selectedCategory == 'grua';
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(28),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              isGrua ? Icons.local_shipping_outlined : Icons.storefront_outlined,
              color: AppColors.cyanLuminous,
              size: 42,
            ),
            const SizedBox(height: 12),
            Text(
              isGrua
                  ? 'Aún no hay servicios de grúa registrados'
                  : (hasActiveFilters
                        ? 'Sin resultados para estos filtros'
                        : 'Directorio vacío'),
              textAlign: TextAlign.center,
              style: const TextStyle(
                color: AppColors.whiteSurface,
                fontSize: 15.5,
                fontWeight: FontWeight.w800,
              ),
            ),
            const SizedBox(height: 6),
            Text(
              isGrua
                  ? 'Pronto sumaremos aliados de grúa y asistencia en carretera recomendados por la comunidad.'
                  : (hasActiveFilters
                        ? 'Prueba con otro departamento, municipio, categoría o palabra clave.'
                        : 'Toca actualizar para descargar el directorio comunitario.'),
              textAlign: TextAlign.center,
              style: const TextStyle(
                color: AppColors.silver,
                fontSize: 12.5,
                height: 1.35,
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildPlaceCard(DirectoryPlace place) {
    final catLabel = PlacesDirectoryService.labelForCategory(place.category);
    final locationLabel = _divipola.formatLocation(
      municipalityCode: place.municipalityCode,
      departmentCode: place.departmentCode,
      city: place.city,
      department: place.department,
    );
    final waDigits = place.cleanedWhatsAppDigits;
    final mapUrl = place.mapUrl;
    final webUrl = place.infoWebsiteUrl;

    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: AppColors.stormNavy,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(
          color: place.isRoyalEnfieldSpecialist
              ? AppColors.cyanLuminous.withValues(alpha: 0.4)
              : const Color(0xFF223C54),
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(
                child: Text(
                  place.name,
                  style: const TextStyle(
                    color: AppColors.whiteSurface,
                    fontSize: 15,
                    fontWeight: FontWeight.w800,
                  ),
                ),
              ),
              const SizedBox(width: 8),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                decoration: BoxDecoration(
                  color: AppColors.cyanLuminous.withValues(alpha: 0.14),
                  borderRadius: BorderRadius.circular(6),
                ),
                child: Text(
                  catLabel,
                  style: const TextStyle(
                    color: AppColors.cyanLuminous,
                    fontSize: 10.5,
                    fontWeight: FontWeight.w800,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 6),
          Wrap(
            spacing: 8,
            runSpacing: 6,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              if (locationLabel.isNotEmpty)
                Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    const Icon(
                      Icons.location_on_outlined,
                      size: 14,
                      color: AppColors.primaryGold,
                    ),
                    const SizedBox(width: 3),
                    Flexible(
                      child: Text(
                        locationLabel,
                        style: const TextStyle(
                          color: AppColors.primaryGold,
                          fontSize: 12,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ),
                  ],
                ),
              if (place.isRoyalEnfieldSpecialist)
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 7,
                    vertical: 2,
                  ),
                  decoration: BoxDecoration(
                    color: const Color(0xFFE05A6D).withValues(alpha: 0.16),
                    borderRadius: BorderRadius.circular(6),
                    border: Border.all(
                      color: const Color(0xFFE05A6D).withValues(alpha: 0.45),
                    ),
                  ),
                  child: const Text(
                    'Especialista RE',
                    style: TextStyle(
                      color: Color(0xFFE05A6D),
                      fontSize: 10,
                      fontWeight: FontWeight.w800,
                    ),
                  ),
                ),
            ],
          ),
          if (place.address != null && place.address!.isNotEmpty) ...[
            const SizedBox(height: 6),
            Text(
              place.address!,
              style: const TextStyle(
                color: AppColors.whiteSurface,
                fontSize: 12,
                fontWeight: FontWeight.w600,
              ),
            ),
          ],
          if (place.description != null && place.description!.isNotEmpty) ...[
            const SizedBox(height: 6),
            Text(
              place.description!,
              style: const TextStyle(
                color: AppColors.silver,
                fontSize: 12.5,
                height: 1.35,
              ),
            ),
          ],
          if (place.benefitSummary != null &&
              place.benefitSummary!.isNotEmpty) ...[
            const SizedBox(height: 8),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
              decoration: BoxDecoration(
                color: const Color(0xFF4CD97B).withValues(alpha: 0.12),
                borderRadius: BorderRadius.circular(8),
                border: Border.all(
                  color: const Color(0xFF4CD97B).withValues(alpha: 0.4),
                ),
              ),
              child: Row(
                children: [
                  const Icon(
                    Icons.local_offer_outlined,
                    size: 14,
                    color: Color(0xFF4CD97B),
                  ),
                  const SizedBox(width: 6),
                  Expanded(
                    child: Text(
                      place.benefitSummary!,
                      style: const TextStyle(
                        color: Color(0xFF4CD97B),
                        fontSize: 11.5,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ],
          const SizedBox(height: 10),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              if (place.hasPhone)
                OutlinedButton.icon(
                  style: OutlinedButton.styleFrom(
                    foregroundColor: AppColors.cyanLuminous,
                    side: BorderSide(
                      color: AppColors.cyanLuminous.withValues(alpha: 0.55),
                    ),
                    visualDensity: VisualDensity.compact,
                    padding: const EdgeInsets.symmetric(
                      horizontal: 10,
                      vertical: 6,
                    ),
                  ),
                  icon: const Icon(Icons.call_outlined, size: 15),
                  label: const Text(
                    'Llamar',
                    style: TextStyle(fontSize: 12, fontWeight: FontWeight.w800),
                  ),
                  onPressed: () {
                    final digits = place.phone!.replaceAll(
                      RegExp(r'[^0-9+]'),
                      '',
                    );
                    unawaited(
                      _launchExternalUrl(
                        'tel:$digits',
                        fallbackCopy: place.phone,
                      ),
                    );
                  },
                ),
              if (waDigits != null)
                OutlinedButton.icon(
                  style: OutlinedButton.styleFrom(
                    foregroundColor: const Color(0xFF4CD97B),
                    side: BorderSide(
                      color: const Color(0xFF4CD97B).withValues(alpha: 0.55),
                    ),
                    visualDensity: VisualDensity.compact,
                    padding: const EdgeInsets.symmetric(
                      horizontal: 10,
                      vertical: 6,
                    ),
                  ),
                  icon: const Icon(Icons.chat_outlined, size: 15),
                  label: const Text(
                    'WhatsApp',
                    style: TextStyle(fontSize: 12, fontWeight: FontWeight.w800),
                  ),
                  onPressed: () {
                    unawaited(
                      _launchExternalUrl(
                        'https://wa.me/$waDigits',
                        fallbackCopy: place.phone ?? waDigits,
                      ),
                    );
                  },
                ),
              if (mapUrl != null)
                OutlinedButton.icon(
                  style: OutlinedButton.styleFrom(
                    foregroundColor: AppColors.primaryGold,
                    side: BorderSide(
                      color: AppColors.primaryGold.withValues(alpha: 0.55),
                    ),
                    visualDensity: VisualDensity.compact,
                    padding: const EdgeInsets.symmetric(
                      horizontal: 10,
                      vertical: 6,
                    ),
                  ),
                  icon: const Icon(Icons.map_outlined, size: 15),
                  label: const Text(
                    'Abrir mapa',
                    style: TextStyle(fontSize: 12, fontWeight: FontWeight.w800),
                  ),
                  onPressed: () => unawaited(_launchExternalUrl(mapUrl)),
                ),
              if (webUrl != null)
                OutlinedButton.icon(
                  style: OutlinedButton.styleFrom(
                    foregroundColor: AppColors.silver,
                    side: BorderSide(
                      color: AppColors.silver.withValues(alpha: 0.45),
                    ),
                    visualDensity: VisualDensity.compact,
                    padding: const EdgeInsets.symmetric(
                      horizontal: 10,
                      vertical: 6,
                    ),
                  ),
                  icon: const Icon(Icons.public_rounded, size: 15),
                  label: const Text(
                    'Sitio web',
                    style: TextStyle(fontSize: 12, fontWeight: FontWeight.w800),
                  ),
                  onPressed: () => unawaited(_launchExternalUrl(webUrl)),
                ),
            ],
          ),
        ],
      ),
    );
  }
}
