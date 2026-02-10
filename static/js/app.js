/**
 * Lórien — Frontend JavaScript
 * Handles interactivity: task completion, modals, mobile nav, AJAX actions.
 */

(function () {
    'use strict';

    // ==========================================
    // Mobile Navigation
    // ==========================================
    const hamburger = document.querySelector('.hamburger');
    const sidebar = document.querySelector('.sidebar');
    const overlay = document.querySelector('.sidebar-overlay');

    if (hamburger) {
        hamburger.addEventListener('click', () => {
            sidebar.classList.toggle('open');
            overlay.classList.toggle('active');
        });
    }

    if (overlay) {
        overlay.addEventListener('click', () => {
            sidebar.classList.remove('open');
            overlay.classList.remove('active');
        });
    }


    // ==========================================
    // Flash Message Auto-dismiss
    // ==========================================
    document.querySelectorAll('.alert').forEach(alert => {
        setTimeout(() => {
            alert.style.transition = 'opacity 0.3s ease, transform 0.3s ease';
            alert.style.opacity = '0';
            alert.style.transform = 'translateY(-10px)';
            setTimeout(() => alert.remove(), 300);
        }, 5000);
    });


    // ==========================================
    // Task Completion (AJAX)
    // ==========================================
    document.querySelectorAll('[data-action="complete-task"]').forEach(btn => {
        btn.addEventListener('click', async function (e) {
            e.preventDefault();
            const taskId = this.dataset.taskId;
            const taskItem = this.closest('.task-item');

            try {
                const resp = await fetch(`/maintenance/${taskId}/complete`, {
                    method: 'POST',
                    headers: { 'Content-Type': 'application/json' },
                });

                if (resp.ok) {
                    // Animate the completion
                    this.innerHTML = '&#10003;';
                    this.classList.add('btn-primary');
                    this.classList.remove('btn-secondary');
                    this.disabled = true;

                    if (taskItem) {
                        taskItem.style.transition = 'opacity 0.5s ease';
                        taskItem.style.opacity = '0.5';
                    }

                    // Update stat counters if they exist
                    updateDashboardStats();

                    // Show a brief success message
                    showToast('Task marked as complete!', 'success');
                } else {
                    showToast('Failed to complete task. Please try again.', 'error');
                }
            } catch (err) {
                showToast('Network error. Please try again.', 'error');
            }
        });
    });


    // ==========================================
    // Delete Confirmation
    // ==========================================
    document.querySelectorAll('[data-action="delete"]').forEach(btn => {
        btn.addEventListener('click', function (e) {
            const name = this.dataset.name || 'this item';
            if (!confirm(`Are you sure you want to delete ${name}? This cannot be undone.`)) {
                e.preventDefault();
            }
        });
    });


    // ==========================================
    // Modal Management
    // ==========================================
    window.openModal = function (modalId) {
        const modal = document.getElementById(modalId);
        if (modal) {
            modal.classList.add('active');
            document.body.style.overflow = 'hidden';
        }
    };

    window.closeModal = function (modalId) {
        const modal = document.getElementById(modalId);
        if (modal) {
            modal.classList.remove('active');
            document.body.style.overflow = '';
        }
    };

    // Close modal on overlay click
    document.querySelectorAll('.modal-overlay').forEach(overlay => {
        overlay.addEventListener('click', function (e) {
            if (e.target === this) {
                this.classList.remove('active');
                document.body.style.overflow = '';
            }
        });
    });

    // Close modal on Escape key
    document.addEventListener('keydown', function (e) {
        if (e.key === 'Escape') {
            document.querySelectorAll('.modal-overlay.active').forEach(modal => {
                modal.classList.remove('active');
            });
            document.body.style.overflow = '';
        }
    });


    // ==========================================
    // Toast Notifications
    // ==========================================
    function showToast(message, type) {
        type = type || 'info';
        const toast = document.createElement('div');
        toast.className = `alert alert-${type}`;
        toast.style.cssText = 'position:fixed;top:20px;right:20px;z-index:9999;min-width:280px;animation:slideIn 0.3s ease;';
        toast.textContent = message;
        document.body.appendChild(toast);

        setTimeout(() => {
            toast.style.transition = 'opacity 0.3s ease, transform 0.3s ease';
            toast.style.opacity = '0';
            toast.style.transform = 'translateY(-10px)';
            setTimeout(() => toast.remove(), 300);
        }, 3000);
    }

    // Make showToast available globally
    window.showToast = showToast;


    // ==========================================
    // Dashboard Stats Refresh
    // ==========================================
    async function updateDashboardStats() {
        try {
            const resp = await fetch('/api/dashboard-stats');
            if (resp.ok) {
                const data = await resp.json();
                const overdueEl = document.querySelector('[data-stat="overdue"]');
                const dueSoonEl = document.querySelector('[data-stat="due-soon"]');
                const completedEl = document.querySelector('[data-stat="completed"]');

                if (overdueEl && data.overdue !== undefined) overdueEl.textContent = data.overdue;
                if (dueSoonEl && data.due_soon !== undefined) dueSoonEl.textContent = data.due_soon;
                if (completedEl && data.completed !== undefined) completedEl.textContent = data.completed;
            }
        } catch (err) {
            // Silent fail — stats will refresh on page reload
        }
    }


    // ==========================================
    // Form Enhancements
    // ==========================================

    // Auto-generate Amazon search URL from purchase item
    const purchaseItemInput = document.getElementById('purchase_item');
    const purchaseUrlInput = document.getElementById('purchase_url');

    if (purchaseItemInput && purchaseUrlInput) {
        purchaseItemInput.addEventListener('blur', function () {
            if (this.value && !purchaseUrlInput.value) {
                const searchTerm = encodeURIComponent(this.value);
                purchaseUrlInput.value = `https://www.amazon.com/s?k=${searchTerm}`;
            }
        });
    }

    // Appliance category icon update
    const categorySelect = document.getElementById('category');
    const categoryIcon = document.getElementById('category-icon');

    if (categorySelect && categoryIcon) {
        const icons = {
            hvac: '\u2744\uFE0F', furnace: '\uD83D\uDD25', water_heater: '\uD83D\uDEB0',
            refrigerator: '\u2744\uFE0F', washer: '\uD83E\uDDFA', dryer: '\uD83C\uDF2C\uFE0F',
            dishwasher: '\uD83C\uDF7D\uFE0F', oven: '\uD83C\uDF73', microwave: '\uD83D\uDCE1',
            garbage_disposal: '\u267B\uFE0F', water_softener: '\uD83D\uDCA7', air_purifier: '\uD83C\uDF2C\uFE0F',
            garage_door: '\uD83D\uDE97', pool_equipment: '\uD83C\uDFCA', sprinkler_system: '\uD83D\uDCA6',
            other: '\uD83D\uDD27'
        };

        categorySelect.addEventListener('change', function () {
            categoryIcon.textContent = icons[this.value] || '\uD83D\uDD27';
        });
    }


    // ==========================================
    // Confirm Navigation Away from Dirty Forms
    // ==========================================
    let formDirty = false;

    document.querySelectorAll('form').forEach(form => {
        form.querySelectorAll('input, select, textarea').forEach(input => {
            input.addEventListener('change', () => { formDirty = true; });
            input.addEventListener('input', () => { formDirty = true; });
        });

        form.addEventListener('submit', () => { formDirty = false; });
    });

    window.addEventListener('beforeunload', function (e) {
        if (formDirty) {
            e.preventDefault();
            e.returnValue = '';
        }
    });

})();
