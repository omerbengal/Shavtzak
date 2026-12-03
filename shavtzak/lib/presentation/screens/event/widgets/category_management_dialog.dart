import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import '../../../../core/debug/logger.dart';
import '../../../../core/theme/app_theme.dart';
import '../../../../core/utils/crud_action_result.dart';
import '../../../../core/utils/rtl_text_field_utils.dart';
import '../../../../domain/entities/category.dart';
import '../../../../data/repositories/event_repository.dart';
import '../../../bloc/category/category_bloc.dart';
import '../../../bloc/category/category_event.dart';
import '../../../bloc/category/category_state.dart';
import '../../../widgets/loading_overlay.dart';
import '../../../widgets/app_text_field.dart';

/// Dispatches a category BLoC event that reports back via a completer, and
/// awaits the result. Shared by the main dialog and its add/edit sub-dialogs
/// (kept top-level since it doesn't touch any instance state).
Future<CrudActionResult> _waitForCategoryAction(
  void Function(CrudActionCompleter completion) dispatch,
) async {
  final completion = Completer<CrudActionResult>();
  dispatch(completion);
  return await completion.future;
}

/// Swatch picker for choosing an optional category color.
/// Shows a "no color" tile followed by one circle per preset palette color.
class _CategoryColorPicker extends StatelessWidget {
  final int? selectedColorValue;
  final ValueChanged<int?> onChanged;

  const _CategoryColorPicker({
    required this.selectedColorValue,
    required this.onChanged,
  });

  @override
  Widget build(BuildContext context) {
    return Wrap(
      spacing: 8,
      runSpacing: 8,
      children: [
        _buildNoColorTile(),
        ...AppTheme.categoryColorPalette.map(_buildColorTile),
      ],
    );
  }

  Widget _buildNoColorTile() {
    final isSelected = selectedColorValue == null;
    return Tooltip(
      message: 'ללא צבע',
      child: InkWell(
        onTap: () => onChanged(null),
        customBorder: const CircleBorder(),
        child: Container(
          width: 36,
          height: 36,
          decoration: BoxDecoration(
            shape: BoxShape.circle,
            color: Colors.grey.shade200,
            border: Border.all(
              color: isSelected ? Colors.black87 : Colors.grey.shade400,
              width: isSelected ? 2.5 : 1,
            ),
          ),
          child: Icon(
            Icons.format_color_reset,
            size: 18,
            color: Colors.grey.shade700,
          ),
        ),
      ),
    );
  }

  Widget _buildColorTile(int colorValue) {
    final color = Color(colorValue);
    final isSelected = selectedColorValue == colorValue;
    // Keep the checkmark visible on light swatches (yellow/lime)
    final checkColor = color.computeLuminance() > 0.5 ? Colors.black87 : Colors.white;
    return InkWell(
      onTap: () => onChanged(colorValue),
      customBorder: const CircleBorder(),
      child: Container(
        width: 36,
        height: 36,
        decoration: BoxDecoration(
          shape: BoxShape.circle,
          color: color,
          border: isSelected ? Border.all(color: Colors.black87, width: 2.5) : null,
        ),
        child: isSelected ? Icon(Icons.check, size: 18, color: checkColor) : null,
      ),
    );
  }
}

/// Dialog for managing categories (add, rename, archive, restore, reorder)
class CategoryManagementDialog extends StatefulWidget {
  const CategoryManagementDialog({super.key});

  @override
  State<CategoryManagementDialog> createState() => _CategoryManagementDialogState();
}

class _CategoryManagementDialogState extends State<CategoryManagementDialog> {
  bool _showArchive = false;
  bool _isLoading = false;

  /// Local optimistic state for reordering - updates immediately via setState
  /// before BLoC/Firestore responds. Cleared when BLoC state updates.
  List<Category>? _pendingReorderedCategories;

  Future<CrudActionResult> _runCategoryMutation({
    required Future<CrudActionResult> Function() action,
  }) async {
    if (_isLoading) {
      return const CrudActionResult.failure('פעולה אחרת עדיין מתבצעת');
    }

    setState(() => _isLoading = true);
    try {
      return await action();
    } finally {
      if (mounted) {
        setState(() => _isLoading = false);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    return Directionality(
      textDirection: TextDirection.rtl,
      child: Stack(
        children: [
          Dialog(
            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
            child: Container(
          width: MediaQuery.of(context).size.width * 0.9,
          constraints: const BoxConstraints(maxWidth: 600, maxHeight: 700),
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              // Header
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  Text(
                    _showArchive ? 'ארכיון קטגוריות' : 'ניהול קטגוריות',
                    style: const TextStyle(
                      fontSize: 24,
                      fontWeight: FontWeight.bold,
                    ),
                  ),
                  Row(
                    children: [
                      // Toggle archive view button
                      IconButton(
                        icon: Icon(_showArchive ? Icons.list : Icons.history),
                        onPressed: () {
                          Logger.action('toggle:archiveView', {'on': !_showArchive});
                          setState(() {
                            _showArchive = !_showArchive;
                          });
                        },
                        tooltip: _showArchive ? 'חזרה לרשימה הראשית' : 'צפייה בארכיון',
                      ),
                      // Close button
                      IconButton(
                        icon: const Icon(Icons.close),
                        onPressed: () {
                          Logger.action('tap:close:categoryDialog');
                          Navigator.of(context).pop();
                        },
                      ),
                    ],
                  ),
                ],
              ),
              const SizedBox(height: 16),
              // Content
              Expanded(
                child: BlocConsumer<CategoryBloc, CategoryState>(
                  listener: (context, state) {
                    // Clear pending reorder state when BLoC updates (Firestore caught up)
                    if (state is CategoriesLoaded && _pendingReorderedCategories != null) {
                      setState(() {
                        _pendingReorderedCategories = null;
                        _isLoading = false;
                      });
                    } else if (state is CategoriesLoaded && _isLoading) {
                      setState(() {
                        _isLoading = false;
                      });
                    }

                    if (state is CategoryError) {
                      setState(() => _isLoading = false);
                      ScaffoldMessenger.of(context).showSnackBar(
                        SnackBar(
                          content: Text(state.message),
                          backgroundColor: Colors.red,
                        ),
                      );
                    }
                  },
                  builder: (context, state) {
                    if (state is CategoryLoading) {
                      return const Center(child: CircularProgressIndicator());
                    } else if (state is CategoriesLoaded) {
                      return _showArchive
                          ? _buildArchiveView(state)
                          : _buildMainView(state);
                    } else if (state is CategoryError) {
                      return Center(
                        child: Column(
                          mainAxisAlignment: MainAxisAlignment.center,
                          children: [
                            const Icon(Icons.error_outline, size: 48, color: Colors.red),
                            const SizedBox(height: 16),
                            Text('שגיאה בטעינת קטגוריות', style: TextStyle(fontSize: 18, color: Colors.red)),
                            const SizedBox(height: 8),
                            Text(
                              state.message,
                              style: const TextStyle(fontSize: 14),
                              textAlign: TextAlign.center,
                            ),
                          ],
                        ),
                      );
                    } else {
                      return const Center(child: Text('טוען קטגוריות...'));
                    }
                  },
                ),
              ),
              // Add new category button (only in main view)
              if (!_showArchive)
                Padding(
                  padding: const EdgeInsets.only(top: 16),
                  child: SizedBox(
                    width: double.infinity,
                    child: ElevatedButton.icon(
                      onPressed: () {
                        Logger.action('open:addCategoryDialog');
                        _showAddCategoryDialog(context);
                      },
                      icon: const Icon(Icons.add),
                      label: const Text('צור קטגוריה חדשה'),
                      style: ElevatedButton.styleFrom(
                        padding: const EdgeInsets.all(16),
                      ),
                    ),
                  ),
                ),
            ],
          ),
        ),
          ),
          LoadingOverlay(isLoading: _isLoading, message: 'מעבד...'),
        ],
      ),
    );
  }

  /// Build main view (active categories)
  Widget _buildMainView(CategoriesLoaded state) {
    // Use pending reordered categories if available (optimistic UI), otherwise use BLoC state
    final activeCategories = _pendingReorderedCategories ?? state.activeCategories;

    if (activeCategories.isEmpty) {
      return const Center(
        child: Text('אין קטגוריות זמינות'),
      );
    }

    return ReorderableListView.builder(
      itemCount: activeCategories.length,
      onReorder: (oldIndex, newIndex) {
        Logger.action('reorder:category', {'from': oldIndex, 'to': newIndex});
        final categories = List<Category>.from(activeCategories);
        if (newIndex > oldIndex) {
          newIndex -= 1;
        }
        final category = categories.removeAt(oldIndex);
        categories.insert(newIndex, category);

        // Optimistic UI update: setState is synchronous, prevents jump-back
        setState(() {
          _pendingReorderedCategories = categories;
        });

        // Dispatch to BLoC for persistence (async)
        context.read<CategoryBloc>().add(ReorderCategories(categories));
      },
      proxyDecorator: (child, index, animation) {
        return AnimatedBuilder(
          animation: animation,
          builder: (context, child) {
            return Directionality(
              textDirection: TextDirection.rtl,
              child: Transform(
                transform: Matrix4.identity()
                  ..scale(1.0, 1.0), // Prevent any transformation
                alignment: Alignment.center,
                child: child,
              ),
            );
          },
          child: child,
        );
      },
      itemBuilder: (context, index) {
        final category = activeCategories[index];
        return Container(
          key: ValueKey(category.id),
          child: _buildCategoryListTile(category, isArchived: false),
        );
      },
    );
  }

  /// Build archive view (archived categories)
  Widget _buildArchiveView(CategoriesLoaded state) {
    final archivedCategories = state.archivedCategories;

    if (archivedCategories.isEmpty) {
      return const Center(
        child: Text('אין קטגוריות בארכיון'),
      );
    }

    return ListView.builder(
      itemCount: archivedCategories.length,
      itemBuilder: (context, index) {
        final category = archivedCategories[index];
        return _buildCategoryListTile(category, isArchived: true);
      },
    );
  }

  /// Build a list tile for a category
  Widget _buildCategoryListTile(Category category, {required bool isArchived}) {
    final tile = Card(
      margin: const EdgeInsets.only(bottom: 8),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(8),
        side: BorderSide(
          color: Colors.grey.shade300,
          width: 1,
        ),
      ),
      child: ListTile(
        leading: isArchived
            ? const Icon(Icons.archive, color: Colors.grey)
            : (category.colorValue != null
                ? Container(
                    width: 20,
                    height: 20,
                    decoration: BoxDecoration(
                      shape: BoxShape.circle,
                      color: Color(category.colorValue!),
                    ),
                  )
                : const Icon(Icons.category, color: Colors.blue)),
        title: Text(
          category.name,
          style: TextStyle(
            fontWeight: FontWeight.bold,
            color: isArchived ? Colors.grey : Colors.black,
          ),
        ),
        subtitle: Text(
          isArchived ? 'בארכיון' : 'פעיל',
          style: TextStyle(
            color: isArchived ? Colors.grey : Colors.green,
          ),
        ),
        trailing: Directionality(
          textDirection: TextDirection.ltr,
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (isArchived) ...[
                // Restore button
                Directionality(
                  textDirection: TextDirection.rtl,
                  child: ElevatedButton.icon(
                    onPressed: () async {
                      Logger.action('tap:restoreCategory', {'categoryId': category.id});
                      final result = await _runCategoryMutation(
                        action: () => _waitForCategoryAction(
                          (completion) => context.read<CategoryBloc>().add(
                                RestoreCategory(
                                  category.id,
                                  completion: completion,
                                ),
                              ),
                        ),
                      );
                      if (!mounted || result.isSuccess) return;
                      ScaffoldMessenger.of(context).showSnackBar(
                        SnackBar(
                          content: Text(
                            result.message ?? 'שגיאה בשחזור קטגוריה',
                          ),
                          backgroundColor: Colors.red,
                        ),
                      );
                    },
                    icon: const Icon(Icons.restore, size: 16, color: Colors.white),
                    label: const Text('שחזר'),
                    style: ElevatedButton.styleFrom(
                      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                    ),
                  ),
                ),
              ] else ...[
                // Reorder handle icon
                const Icon(Icons.drag_handle, color: Colors.grey, size: 20),
                const SizedBox(width: 4),
                // Archive button
                IconButton(
                  icon: const Icon(Icons.archive, color: Colors.orange, size: 20),
                  tooltip: 'העבר לארכיון',
                  onPressed: () {
                    Logger.action('tap:archiveCategory', {'categoryId': category.id});
                    _confirmArchiveCategory(context, category);
                  },
                  padding: EdgeInsets.zero,
                  constraints: const BoxConstraints(),
                ),
                const SizedBox(width: 4),
                // Delete button
                IconButton(
                  icon: const Icon(Icons.delete, color: Colors.red, size: 20),
                  tooltip: 'מחק לצמיתות',
                  onPressed: () {
                    Logger.action('tap:deleteCategory', {'categoryId': category.id});
                    _confirmDeleteCategory(context, category);
                  },
                  padding: EdgeInsets.zero,
                  constraints: const BoxConstraints(),
                ),
              ],
            ],
          ),
        ),
        onTap: isArchived
            ? null
            : () {
                Logger.action('open:renameDialog', {'categoryId': category.id});
                _showRenameDialog(context, category);
              },
      ),
    );
    // The category's שמ"פ switch is on (Omer, msg 8702): a small green line
    // across the card, under the tile, so it stays on one line on a phone.
    if (isArchived || !category.trackShamapChanges) return tile;
    return Card(
      margin: const EdgeInsets.only(bottom: 8),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(8),
        side: BorderSide(color: Colors.grey.shade300, width: 1),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          tile.child!,
          Padding(
            padding: const EdgeInsetsDirectional.only(start: 16, end: 16, bottom: 10),
            child: Row(
              children: [
                Icon(Icons.track_changes, size: 14, color: Colors.green.shade700),
                const SizedBox(width: 4),
                Text(
                  'מעקב שינויים דולק',
                  style: TextStyle(fontSize: 12, color: Colors.green.shade700),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  /// Show confirmation dialog for archiving a category
  Future<void> _confirmArchiveCategory(BuildContext context, Category category) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => Directionality(
        textDirection: TextDirection.rtl,
        child: AlertDialog(
          title: const Text('העבר לארכיון?'),
          content: Text('האם להעביר את הקטגוריה "${category.name}" לארכיון?\n\nניתן יהיה לשחזר את הקטגוריה מהארכיון לאחר מכן.'),
          actions: [
            TextButton(
              onPressed: () {
                Logger.action('tap:cancel:archiveCategory', {'categoryId': category.id});
                Navigator.of(context).pop(false);
              },
              child: const Text('ביטול'),
            ),
            ElevatedButton(
              onPressed: () {
                Logger.action('tap:confirmArchiveCategory', {'categoryId': category.id});
                Navigator.of(context).pop(true);
              },
              child: const Text('העבר לארכיון'),
            ),
          ],
        ),
      ),
    );

    if (confirmed == true && context.mounted) {
      final result = await _runCategoryMutation(
        action: () => _waitForCategoryAction(
          (completion) => context.read<CategoryBloc>().add(
                DeleteCategory(category.id, completion: completion),
              ),
        ),
      );
      if (!mounted || result.isSuccess) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(result.message ?? 'שגיאה בהעברת קטגוריה לארכיון'),
          backgroundColor: Colors.red,
        ),
      );
    }
  }

  /// Show confirmation dialog for permanently deleting a category.
  /// If events use this category, the admin is prompted to either
  /// clear the association on all events and then delete, or archive instead.
  Future<void> _confirmDeleteCategory(BuildContext context, Category category) async {
    // Check if any events reference this category
    final eventRepo = context.read<EventRepository>();
    final allEvents = await eventRepo.getAllEvents();
    final affectedEvents = allEvents.where((e) => e.categoryId == category.id).toList();

    if (!context.mounted) return;

    if (affectedEvents.isNotEmpty) {
      // Events use this category — offer: archive, or clear + delete
      final choice = await showDialog<String>(
        context: context,
        builder: (context) => Directionality(
          textDirection: TextDirection.rtl,
          child: AlertDialog(
            title: Text(
              'מחק קטגוריה "${category.name}"?',
              style: const TextStyle(color: Colors.red),
            ),
            content: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text(
                  'אירועים שמשויכים לקטגוריה:',
                  style: TextStyle(fontWeight: FontWeight.bold),
                ),
                const SizedBox(height: 8),
                ...affectedEvents.map((event) => Padding(
                  padding: const EdgeInsets.symmetric(vertical: 2),
                  child: Row(
                    children: [
                      const Icon(Icons.circle, size: 8, color: Colors.grey),
                      const SizedBox(width: 8),
                      Text(event.name),
                    ],
                  ),
                )),
              ],
            ),
            actions: [
              TextButton(
                onPressed: () {
                  Logger.action('tap:cancel:deleteCategory', {'categoryId': category.id});
                  Navigator.of(context).pop(null);
                },
                child: const Text('ביטול'),
              ),
              ElevatedButton.icon(
                onPressed: () {
                  Logger.action('tap:archiveCategoryInstead', {'categoryId': category.id});
                  Navigator.of(context).pop('archive');
                },
                icon: const Icon(Icons.archive, color: Colors.white),
                label: const Text('העבר לארכיון'),
                style: ElevatedButton.styleFrom(
                  backgroundColor: Colors.blue,
                  foregroundColor: Colors.white,
                ),
              ),
              ElevatedButton.icon(
                onPressed: () {
                  Logger.action('tap:clearAndDeleteCategory', {
                    'categoryId': category.id,
                    'affectedCount': affectedEvents.length,
                  });
                  Navigator.of(context).pop('clear_and_delete');
                },
                icon: const Icon(Icons.delete, color: Colors.white),
                label: const Text('הסר מכל האירועים ומחק לצמיתות'),
                style: ElevatedButton.styleFrom(
                  backgroundColor: Colors.red,
                  foregroundColor: Colors.white,
                ),
              ),
            ],
          ),
        ),
      );

      if (!context.mounted) return;

      if (choice == 'archive') {
        final result = await _runCategoryMutation(
          action: () => _waitForCategoryAction(
            (completion) => context.read<CategoryBloc>().add(
                  DeleteCategory(category.id, completion: completion),
                ),
          ),
        );
        if (mounted && result.isFailure) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(
              content: Text(result.message ?? 'שגיאה בהעברת קטגוריה לארכיון'),
              backgroundColor: Colors.red,
            ),
          );
        }
      } else if (choice == 'clear_and_delete') {
        setState(() => _isLoading = true);
        // Clear categoryId on every affected event
        for (final event in affectedEvents) {
          await eventRepo.updateEvent(event.copyWith(clearCategoryId: true));
        }
        // Now safe to permanently delete the category
        if (context.mounted) {
          final result = await _waitForCategoryAction(
            (completion) => context.read<CategoryBloc>().add(
                  PermanentlyDeleteCategory(
                    category.id,
                    completion: completion,
                  ),
                ),
          );
          if (result.isFailure && mounted) {
            ScaffoldMessenger.of(context).showSnackBar(
              SnackBar(
                content: Text(result.message ?? 'שגיאה במחיקת קטגוריה'),
                backgroundColor: Colors.red,
              ),
            );
          }
        }
        if (mounted) {
          setState(() => _isLoading = false);
        }
      }
    } else {
      // No events use this category — simple confirmation
      final confirmed = await showDialog<bool>(
        context: context,
        builder: (context) => Directionality(
          textDirection: TextDirection.rtl,
          child: AlertDialog(
            title: const Text('מחק קטגוריה?', style: TextStyle(color: Colors.red)),
            content: Text('האם למחוק את הקטגוריה "${category.name}" לצמיתות?\n\nלא ניתן יהיה לשחזר את הקטגוריה לאחר מחיקה!'),
            actions: [
              TextButton(
                onPressed: () {
                  Logger.action('tap:cancel:deleteCategory', {'categoryId': category.id});
                  Navigator.of(context).pop(false);
                },
                child: const Text('ביטול'),
              ),
              ElevatedButton(
                onPressed: () {
                  Logger.action('tap:confirmDeleteCategory', {'categoryId': category.id});
                  Navigator.of(context).pop(true);
                },
                style: ElevatedButton.styleFrom(
                  backgroundColor: Colors.red,
                  foregroundColor: Colors.white,
                ),
                child: const Text('מחק לצמיתות'),
              ),
            ],
          ),
        ),
      );

      if (confirmed == true && context.mounted) {
        final result = await _runCategoryMutation(
          action: () => _waitForCategoryAction(
            (completion) => context.read<CategoryBloc>().add(
                  PermanentlyDeleteCategory(
                    category.id,
                    completion: completion,
                  ),
                ),
          ),
        );
        if (!mounted || result.isSuccess) return;
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(result.message ?? 'שגיאה במחיקת קטגוריה'),
            backgroundColor: Colors.red,
          ),
        );
      }
    }
  }

  /// Show dialog to add a new category.
  /// The controller/focus node are owned by _AddCategoryDialogState and
  /// disposed in State.dispose() — NOT in a showDialog().then(), which would
  /// fire on pop-initiation while the dialog is still mounted through its
  /// exit transition (use-after-dispose crash).
  void _showAddCategoryDialog(BuildContext context) {
    showDialog(
      context: context,
      builder: (_) => const _AddCategoryDialog(),
    );
  }

  /// Show dialog to edit a category (name and/or color).
  /// Same ownership fix as _showAddCategoryDialog above.
  void _showRenameDialog(BuildContext context, Category category) {
    showDialog(
      context: context,
      builder: (_) => _EditCategoryDialog(category: category),
    );
  }
}

/// Dialog for creating a new category. A StatefulWidget so the
/// TextEditingController/FocusNode are owned by the State and disposed in
/// State.dispose() — guaranteed to run only after this widget unmounts,
/// unlike a showDialog().then() callback which fires as soon as the pop is
/// initiated (before the exit transition finishes).
class _AddCategoryDialog extends StatefulWidget {
  const _AddCategoryDialog();

  @override
  State<_AddCategoryDialog> createState() => _AddCategoryDialogState();
}

class _AddCategoryDialogState extends State<_AddCategoryDialog> {
  late final TextEditingController _controller;
  late final FocusNode _focusNode;
  bool _isSaving = false;
  int? _selectedColorValue;

  @override
  void initState() {
    super.initState();
    _controller = TextEditingController();
    _focusNode = createRtlCursorFixedFocusNode(_controller);
  }

  @override
  void dispose() {
    _controller.dispose();
    _focusNode.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Directionality(
      textDirection: TextDirection.rtl,
      child: AlertDialog(
        title: const Text('צור קטגוריה חדשה'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            AppTextField(
              controller: _controller,
              focusNode: _focusNode,
              decoration: const InputDecoration(
                labelText: 'שם הקטגוריה',
                border: OutlineInputBorder(),
              ),
            ),
            const SizedBox(height: 12),
            const Align(
              alignment: Alignment.centerRight,
              child: Text('צבע (אופציונלי)', style: TextStyle(fontWeight: FontWeight.w500)),
            ),
            const SizedBox(height: 8),
            _CategoryColorPicker(
              selectedColorValue: _selectedColorValue,
              onChanged: (value) => setState(() => _selectedColorValue = value),
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: _isSaving
                ? null
                : () {
                    Logger.action('tap:cancel:addCategory');
                    Navigator.of(context).pop();
                  },
            child: const Text('ביטול'),
          ),
          ElevatedButton(
            onPressed: _isSaving
                ? null
                : () async {
                    Logger.action('tap:createCategory');
                    if (_controller.text.trim().isEmpty) {
                      return;
                    }
                    setState(() => _isSaving = true);
                    final result = await _waitForCategoryAction(
                      (completion) => context.read<CategoryBloc>().add(
                            CreateCategory(
                              _controller.text.trim(),
                              colorValue: _selectedColorValue,
                              completion: completion,
                            ),
                          ),
                    );
                    if (!context.mounted) {
                      return;
                    }
                    if (result.isFailure) {
                      setState(() => _isSaving = false);
                      ScaffoldMessenger.of(context).showSnackBar(
                        SnackBar(
                          content: Text(
                            result.message ?? 'שגיאה ביצירת קטגוריה',
                          ),
                          backgroundColor: Colors.red,
                        ),
                      );
                      return;
                    }
                    Navigator.of(context).pop();
                  },
            child: _isSaving
                ? const SizedBox(
                    width: 18,
                    height: 18,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                : const Text('צור'),
          ),
        ],
      ),
    );
  }
}

/// Dialog for editing a category's name/color. Same StatefulWidget ownership
/// fix as _AddCategoryDialog above.
class _EditCategoryDialog extends StatefulWidget {
  final Category category;

  const _EditCategoryDialog({required this.category});

  @override
  State<_EditCategoryDialog> createState() => _EditCategoryDialogState();
}

class _EditCategoryDialogState extends State<_EditCategoryDialog> {
  late final TextEditingController _controller;
  late final FocusNode _focusNode;
  bool _isSaving = false;
  int? _selectedColorValue;
  bool _trackShamapChanges = false;

  @override
  void initState() {
    super.initState();
    _controller = TextEditingController(text: widget.category.name);
    _focusNode = createRtlCursorFixedFocusNode(_controller);
    _selectedColorValue = widget.category.colorValue;
    _trackShamapChanges = widget.category.trackShamapChanges;
  }

  @override
  void dispose() {
    _controller.dispose();
    _focusNode.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final category = widget.category;
    return Directionality(
      textDirection: TextDirection.rtl,
      child: AlertDialog(
        title: const Text('עריכת קטגוריה'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            AppTextField(
              controller: _controller,
              focusNode: _focusNode,
              decoration: const InputDecoration(
                labelText: 'שם הקטגוריה',
                border: OutlineInputBorder(),
              ),
            ),
            const SizedBox(height: 12),
            const Align(
              alignment: Alignment.centerRight,
              child: Text('צבע (אופציונלי)', style: TextStyle(fontWeight: FontWeight.w500)),
            ),
            const SizedBox(height: 8),
            _CategoryColorPicker(
              selectedColorValue: _selectedColorValue,
              onChanged: (value) => setState(() => _selectedColorValue = value),
            ),
            const SizedBox(height: 8),
            // The category's שמ"פ switch (Omer, msg 8697): on = every event
            // in it is tracked, whatever the event's own switch says.
            SwitchListTile(
              key: const Key('category-track-shamap'),
              contentPadding: EdgeInsets.zero,
              title: const Text('מעקב שינויים לשמ"פ'),
              subtitle: const Text(
                'מעכשיו כל שינוי לחבר צוות לא קבוע בכל האירועים של הקטגוריה יופיע במסך "שינויים לשמ"פ"',
              ),
              value: _trackShamapChanges,
              onChanged: (v) {
                Logger.action('toggle:categoryTrackShamap', {'categoryId': category.id, 'on': v});
                setState(() => _trackShamapChanges = v);
              },
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: _isSaving
                ? null
                : () {
                    Logger.action('tap:cancel:renameCategory', {'categoryId': category.id});
                    Navigator.of(context).pop();
                  },
            child: const Text('ביטול'),
          ),
          ElevatedButton(
            onPressed: _isSaving
                ? null
                : () async {
                    Logger.action('tap:renameCategory', {'categoryId': category.id});
                    // Resolve the freshest category from live bloc state so we
                    // don't write back stale fields (e.g. sortOrder/isArchived
                    // changed by another admin since the dialog was opened).
                    final blocState = context.read<CategoryBloc>().state;
                    final freshCategory = blocState is CategoriesLoaded
                        ? [
                            ...blocState.activeCategories,
                            ...blocState.archivedCategories,
                          ].firstWhere(
                            (c) => c.id == category.id,
                            orElse: () => category,
                          )
                        : category;
                    final trimmedName = _controller.text.trim();
                    final nameChanged =
                        trimmedName.isNotEmpty && trimmedName != freshCategory.name;
                    final colorChanged = _selectedColorValue != freshCategory.colorValue;
                    final trackChanged =
                        _trackShamapChanges != freshCategory.trackShamapChanges;
                    if (trimmedName.isEmpty ||
                        (!nameChanged && !colorChanged && !trackChanged)) {
                      return;
                    }
                    setState(() => _isSaving = true);
                    final updatedCategory = freshCategory.copyWith(
                      name: trimmedName,
                      colorValue: _selectedColorValue,
                      clearColorValue: _selectedColorValue == null,
                      trackShamapChanges: _trackShamapChanges,
                    );
                    final result = await _waitForCategoryAction(
                      (completion) => context.read<CategoryBloc>().add(
                            UpdateCategory(
                              updatedCategory,
                              completion: completion,
                            ),
                          ),
                    );
                    if (!context.mounted) {
                      return;
                    }
                    if (result.isFailure) {
                      setState(() => _isSaving = false);
                      ScaffoldMessenger.of(context).showSnackBar(
                        SnackBar(
                          content: Text(
                            result.message ?? 'שגיאה בעדכון קטגוריה',
                          ),
                          backgroundColor: Colors.red,
                        ),
                      );
                      return;
                    }
                    Navigator.of(context).pop();
                  },
            child: _isSaving
                ? const SizedBox(
                    width: 18,
                    height: 18,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                : const Text('שמור'),
          ),
        ],
      ),
    );
  }
}
