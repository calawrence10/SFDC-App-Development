"""
Lórien — Home Guardian
Main application server with all route handlers.
"""

import uuid
from datetime import datetime, timedelta, timezone

from framework import App, redirect, json_response, flash
from database import init_db, query_one, query_all, execute, get_db
from auth import (
    create_user, authenticate, create_session, destroy_session, auth_middleware
)
from seed_data import (
    HOME_TASKS, APPLIANCE_TASKS, APPLIANCE_CATEGORIES,
    MAINTENANCE_CATEGORIES, PRIORITIES, HOME_TYPES
)

# Initialize the app
app = App()
app.add_middleware(auth_middleware)


# ============================================
# Helper Functions
# ============================================

def get_user_home(user_id):
    """Get the user's home (first one)."""
    return query_one("SELECT * FROM homes WHERE user_id = ?", [user_id])


def get_category_label(category):
    """Get display label for an appliance category."""
    for val, label in APPLIANCE_CATEGORIES:
        if val == category:
            return label
    return category.replace('_', ' ').title()


def compute_task_status(task):
    """Compute the status of a maintenance task based on last completion."""
    last = query_one(
        "SELECT completed_at FROM task_completions WHERE task_id = ? ORDER BY completed_at DESC LIMIT 1",
        [task['id']]
    )

    now = datetime.now(timezone.utc)

    if last and last['completed_at']:
        try:
            last_date = datetime.fromisoformat(last['completed_at'])
            if last_date.tzinfo is None:
                last_date = last_date.replace(tzinfo=timezone.utc)
        except (ValueError, TypeError):
            last_date = now - timedelta(days=task['frequency_days'] + 1)
    else:
        # Never completed — consider it due based on creation date
        try:
            created = datetime.fromisoformat(task['created_at'])
            if created.tzinfo is None:
                created = created.replace(tzinfo=timezone.utc)
            last_date = created
        except (ValueError, TypeError):
            last_date = now - timedelta(days=task['frequency_days'] + 1)

    next_due = last_date + timedelta(days=task['frequency_days'])
    days_until = (next_due - now).days

    result = dict(task)
    result['next_due'] = next_due
    result['days_until_due'] = days_until
    result['last_completed'] = last['completed_at'] if last else None

    if last and last['completed_at']:
        try:
            lc = datetime.fromisoformat(last['completed_at'])
            result['last_completed_display'] = lc.strftime('%b %d, %Y')
        except (ValueError, TypeError):
            result['last_completed_display'] = 'Unknown'
    else:
        result['last_completed_display'] = None

    if days_until < 0:
        result['status'] = 'overdue'
        result['status_label'] = f'{abs(days_until)}d overdue'
        result['days_overdue'] = abs(days_until)
    elif days_until <= 7:
        result['status'] = 'due_soon'
        result['status_label'] = f'Due in {days_until}d'
    else:
        result['status'] = 'upcoming'
        result['status_label'] = f'Due in {days_until}d'

    # Frequency label
    freq = task['frequency_days']
    if freq == 30:
        result['frequency_label'] = 'month'
    elif freq == 60:
        result['frequency_label'] = '2 months'
    elif freq == 90:
        result['frequency_label'] = '3 months'
    elif freq == 180:
        result['frequency_label'] = '6 months'
    elif freq == 365:
        result['frequency_label'] = 'year'
    else:
        result['frequency_label'] = f'{freq} days'

    # Appliance name
    if task.get('appliance_id'):
        appliance = query_one("SELECT name FROM appliances WHERE id = ?", [task['appliance_id']])
        result['appliance_name'] = appliance['name'] if appliance else None
    else:
        result['appliance_name'] = None

    return result


def seed_home_tasks(home_id):
    """Create default home maintenance tasks for a new home."""
    for task_data in HOME_TASKS:
        task_id = str(uuid.uuid4())
        execute("""
            INSERT INTO maintenance_tasks (id, home_id, title, description, frequency_days,
                                           category, priority, purchase_url, purchase_item, is_custom)
            VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, 0)
        """, [
            task_id, home_id, task_data['title'], task_data['description'],
            task_data['frequency_days'], task_data['category'], task_data['priority'],
            task_data['purchase_url'], task_data['purchase_item']
        ])


def seed_appliance_tasks(home_id, appliance_id, category):
    """Create maintenance tasks for a newly added appliance."""
    tasks = APPLIANCE_TASKS.get(category, [])
    for task_data in tasks:
        existing = query_one(
            "SELECT id FROM maintenance_tasks WHERE home_id = ? AND title = ? AND appliance_id = ?",
            [home_id, task_data['title'], appliance_id]
        )
        if existing:
            continue

        task_id = str(uuid.uuid4())
        execute("""
            INSERT INTO maintenance_tasks (id, home_id, appliance_id, title, description,
                                           frequency_days, category, priority, purchase_url,
                                           purchase_item, is_custom)
            VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, 0)
        """, [
            task_id, home_id, appliance_id, task_data['title'], task_data['description'],
            task_data['frequency_days'], task_data['category'], task_data['priority'],
            task_data['purchase_url'], task_data['purchase_item']
        ])


# ============================================
# Auth Routes
# ============================================

@app.route('/')
def index(request):
    if request.user:
        return redirect('/dashboard')
    return redirect('/login')


@app.route('/login')
def login_page(request):
    return app.render(request, 'login.html', active_page='')


@app.route('/login', methods=['POST'])
def login_submit(request):
    email = request.form.get('email', '').strip()
    password = request.form.get('password', '')

    if not email or not password:
        return app.render(request, 'login.html', error='Please enter email and password.', email=email)

    user = authenticate(email, password)
    if not user:
        return app.render(request, 'login.html', error='Invalid email or password.', email=email)

    session_id = create_session(user['id'])
    resp = redirect('/dashboard')
    resp.set_cookie('session_id', session_id)
    return resp


@app.route('/register')
def register_page(request):
    return app.render(request, 'register.html', active_page='')


@app.route('/register', methods=['POST'])
def register_submit(request):
    name = request.form.get('name', '').strip()
    email = request.form.get('email', '').strip()
    password = request.form.get('password', '')
    password_confirm = request.form.get('password_confirm', '')

    if not name or not email or not password:
        return app.render(request, 'register.html',
                          error='All fields are required.', name=name, email=email)

    if len(password) < 8:
        return app.render(request, 'register.html',
                          error='Password must be at least 8 characters.', name=name, email=email)

    if password != password_confirm:
        return app.render(request, 'register.html',
                          error='Passwords do not match.', name=name, email=email)

    user = create_user(email, password, name)
    if not user:
        return app.render(request, 'register.html',
                          error='An account with this email already exists.', name=name, email=email)

    session_id = create_session(user['id'])
    resp = redirect('/home/setup')
    resp.set_cookie('session_id', session_id)
    flash(request, resp, 'Welcome to Lórien! Let\'s set up your home.', 'success')
    return resp


@app.route('/logout')
def logout(request):
    destroy_session(request.session_id)
    resp = redirect('/login')
    resp.delete_cookie('session_id')
    return resp


# ============================================
# Dashboard
# ============================================

@app.route('/dashboard')
def dashboard(request):
    home = get_user_home(request.user['id'])

    if not home:
        return app.render(request, 'dashboard.html', active_page='dashboard', home=None)

    # Get all tasks and compute statuses
    tasks = query_all(
        "SELECT * FROM maintenance_tasks WHERE home_id = ? ORDER BY priority DESC",
        [home['id']]
    )
    enriched = [compute_task_status(t) for t in tasks]

    overdue = [t for t in enriched if t['status'] == 'overdue']
    overdue.sort(key=lambda t: t['days_overdue'], reverse=True)

    due_soon = [t for t in enriched if t['status'] == 'due_soon']
    due_soon.sort(key=lambda t: t['days_until_due'])

    # Completed in last 30 days
    thirty_days_ago = (datetime.now(timezone.utc) - timedelta(days=30)).isoformat()
    recent = query_all("""
        SELECT tc.completed_at, mt.title as task_title
        FROM task_completions tc
        JOIN maintenance_tasks mt ON mt.id = tc.task_id
        WHERE mt.home_id = ?
        AND tc.completed_at >= ?
        ORDER BY tc.completed_at DESC
    """, [home['id'], thirty_days_ago])

    for r in recent:
        try:
            dt = datetime.fromisoformat(r['completed_at'])
            r['completed_at_display'] = dt.strftime('%b %d')
        except (ValueError, TypeError):
            r['completed_at_display'] = 'Unknown'

    appliance_count = query_one(
        "SELECT COUNT(*) as cnt FROM appliances WHERE home_id = ?", [home['id']]
    )['cnt']

    return app.render(request, 'dashboard.html',
                      active_page='dashboard',
                      home=home,
                      overdue_tasks=overdue,
                      upcoming_tasks=due_soon,
                      overdue_count=len(overdue),
                      due_soon_count=len(due_soon),
                      completed_count=len(recent),
                      appliance_count=appliance_count,
                      recent_completions=recent)


@app.route('/api/dashboard-stats')
def dashboard_stats_api(request):
    home = get_user_home(request.user['id'])
    if not home:
        return json_response({'overdue': 0, 'due_soon': 0, 'completed': 0})

    tasks = query_all("SELECT * FROM maintenance_tasks WHERE home_id = ?", [home['id']])
    enriched = [compute_task_status(t) for t in tasks]

    thirty_days_ago = (datetime.now(timezone.utc) - timedelta(days=30)).isoformat()
    completed = query_one("""
        SELECT COUNT(*) as cnt FROM task_completions tc
        JOIN maintenance_tasks mt ON mt.id = tc.task_id
        WHERE mt.home_id = ? AND tc.completed_at >= ?
    """, [home['id'], thirty_days_ago])

    return json_response({
        'overdue': len([t for t in enriched if t['status'] == 'overdue']),
        'due_soon': len([t for t in enriched if t['status'] == 'due_soon']),
        'completed': completed['cnt'] if completed else 0
    })


# ============================================
# Home Setup
# ============================================

@app.route('/home/setup')
def home_setup_page(request):
    home = get_user_home(request.user['id'])
    return app.render(request, 'home_setup.html',
                      active_page='home', home=home, home_types=HOME_TYPES)


@app.route('/home/setup', methods=['POST'])
def home_setup_submit(request):
    home = get_user_home(request.user['id'])

    name = request.form.get('name', 'My Home').strip()
    home_type = request.form.get('home_type', 'single_family')
    year_built = request.form.get('year_built', '').strip()
    square_footage = request.form.get('square_footage', '').strip()
    bedrooms = request.form.get('bedrooms', '').strip()
    bathrooms = request.form.get('bathrooms', '').strip()
    address = request.form.get('address', '').strip()
    notes = request.form.get('notes', '').strip()

    year_built = int(year_built) if year_built else None
    square_footage = int(square_footage) if square_footage else None
    bedrooms = int(bedrooms) if bedrooms else None
    bathrooms = float(bathrooms) if bathrooms else None

    if home:
        execute("""
            UPDATE homes SET name=?, home_type=?, year_built=?, square_footage=?,
            bedrooms=?, bathrooms=?, address=?, notes=? WHERE id=?
        """, [name, home_type, year_built, square_footage, bedrooms, bathrooms,
              address, notes, home['id']])
        resp = redirect('/dashboard')
        flash(request, resp, 'Home profile updated.', 'success')
        return resp
    else:
        home_id = str(uuid.uuid4())
        execute("""
            INSERT INTO homes (id, user_id, name, home_type, year_built, square_footage,
                               bedrooms, bathrooms, address, notes)
            VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
        """, [home_id, request.user['id'], name, home_type, year_built,
              square_footage, bedrooms, bathrooms, address, notes])

        seed_home_tasks(home_id)

        resp = redirect('/appliances/add')
        flash(request, resp, 'Home created! Now add your appliances.', 'success')
        return resp


# ============================================
# Appliances
# ============================================

@app.route('/appliances')
def appliances_list(request):
    home = get_user_home(request.user['id'])
    if not home:
        return redirect('/home/setup')

    appliances = query_all(
        "SELECT * FROM appliances WHERE home_id = ? ORDER BY name", [home['id']]
    )
    for a in appliances:
        a['category_label'] = get_category_label(a['category'])

    return app.render(request, 'appliances.html',
                      active_page='appliances', appliances=appliances)


@app.route('/appliances/add')
def appliance_add_page(request):
    home = get_user_home(request.user['id'])
    if not home:
        return redirect('/home/setup')

    return app.render(request, 'appliance_form.html',
                      active_page='appliances', appliance=None,
                      categories=APPLIANCE_CATEGORIES)


@app.route('/appliances/add', methods=['POST'])
def appliance_add_submit(request):
    home = get_user_home(request.user['id'])
    if not home:
        return redirect('/home/setup')

    name = request.form.get('name', '').strip()
    category = request.form.get('category', '').strip()
    brand = request.form.get('brand', '').strip()
    model = request.form.get('model', '').strip()
    year_installed = request.form.get('year_installed', '').strip()
    location = request.form.get('location', '').strip()
    notes = request.form.get('notes', '').strip()

    if not name or not category:
        return app.render(request, 'appliance_form.html',
                          active_page='appliances', appliance=request.form,
                          categories=APPLIANCE_CATEGORIES,
                          error='Name and category are required.')

    appliance_id = str(uuid.uuid4())
    year_val = int(year_installed) if year_installed else None

    execute("""
        INSERT INTO appliances (id, home_id, name, category, brand, model,
                                year_installed, location, notes)
        VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)
    """, [appliance_id, home['id'], name, category, brand, model,
          year_val, location, notes])

    seed_appliance_tasks(home['id'], appliance_id, category)

    resp = redirect('/appliances')
    flash(request, resp, f'{name} added with maintenance tasks!', 'success')
    return resp


@app.route('/appliances/<id>/edit')
def appliance_edit_page(request, id):
    appliance = query_one("SELECT * FROM appliances WHERE id = ?", [id])
    if not appliance:
        return redirect('/appliances')

    return app.render(request, 'appliance_form.html',
                      active_page='appliances', appliance=appliance,
                      categories=APPLIANCE_CATEGORIES)


@app.route('/appliances/<id>/edit', methods=['POST'])
def appliance_edit_submit(request, id):
    appliance = query_one("SELECT * FROM appliances WHERE id = ?", [id])
    if not appliance:
        return redirect('/appliances')

    name = request.form.get('name', '').strip()
    category = request.form.get('category', '').strip()
    brand = request.form.get('brand', '').strip()
    model = request.form.get('model', '').strip()
    year_installed = request.form.get('year_installed', '').strip()
    location = request.form.get('location', '').strip()
    notes = request.form.get('notes', '').strip()

    if not name or not category:
        return app.render(request, 'appliance_form.html',
                          active_page='appliances', appliance=request.form,
                          categories=APPLIANCE_CATEGORIES,
                          error='Name and category are required.')

    year_val = int(year_installed) if year_installed else None

    execute("""
        UPDATE appliances SET name=?, category=?, brand=?, model=?,
        year_installed=?, location=?, notes=? WHERE id=?
    """, [name, category, brand, model, year_val, location, notes, id])

    resp = redirect('/appliances')
    flash(request, resp, f'{name} updated.', 'success')
    return resp


@app.route('/appliances/<id>/delete', methods=['POST'])
def appliance_delete(request, id):
    appliance = query_one("SELECT name FROM appliances WHERE id = ?", [id])
    if appliance:
        execute("DELETE FROM appliances WHERE id = ?", [id])
        resp = redirect('/appliances')
        flash(request, resp, f'{appliance["name"]} removed.', 'success')
        return resp
    return redirect('/appliances')


# ============================================
# Maintenance
# ============================================

@app.route('/maintenance')
def maintenance_list(request):
    home = get_user_home(request.user['id'])
    if not home:
        return redirect('/home/setup')

    filter_type = request.get_query('filter')

    tasks = query_all(
        "SELECT * FROM maintenance_tasks WHERE home_id = ? ORDER BY created_at",
        [home['id']]
    )
    enriched = [compute_task_status(t) for t in tasks]

    counts = {
        'all': len(enriched),
        'overdue': len([t for t in enriched if t['status'] == 'overdue']),
        'due_soon': len([t for t in enriched if t['status'] == 'due_soon']),
        'upcoming': len([t for t in enriched if t['status'] == 'upcoming']),
    }

    if filter_type:
        enriched = [t for t in enriched if t['status'] == filter_type]

    # Sort: overdue first (most overdue), then due soon, then upcoming
    status_order = {'overdue': 0, 'due_soon': 1, 'upcoming': 2}
    enriched.sort(key=lambda t: (status_order.get(t['status'], 3), t['days_until_due']))

    return app.render(request, 'maintenance.html',
                      active_page='maintenance', tasks=enriched,
                      filter=filter_type, counts=counts)


@app.route('/maintenance/add')
def maintenance_add_page(request):
    home = get_user_home(request.user['id'])
    if not home:
        return redirect('/home/setup')

    appliances = query_all(
        "SELECT id, name FROM appliances WHERE home_id = ? ORDER BY name", [home['id']]
    )

    return app.render(request, 'maintenance_form.html',
                      active_page='maintenance', task=None,
                      categories=MAINTENANCE_CATEGORIES,
                      priorities=PRIORITIES,
                      appliances=appliances)


@app.route('/maintenance/add', methods=['POST'])
def maintenance_add_submit(request):
    home = get_user_home(request.user['id'])
    if not home:
        return redirect('/home/setup')

    title = request.form.get('title', '').strip()
    description = request.form.get('description', '').strip()
    frequency_days = request.form.get('frequency_days', '90').strip()
    priority = request.form.get('priority', 'medium')
    category = request.form.get('category', 'other')
    appliance_id = request.form.get('appliance_id', '').strip() or None
    purchase_item = request.form.get('purchase_item', '').strip()
    purchase_url = request.form.get('purchase_url', '').strip()

    if not title:
        appliances = query_all(
            "SELECT id, name FROM appliances WHERE home_id = ? ORDER BY name", [home['id']]
        )
        return app.render(request, 'maintenance_form.html',
                          active_page='maintenance', task=request.form,
                          categories=MAINTENANCE_CATEGORIES,
                          priorities=PRIORITIES, appliances=appliances,
                          error='Task name is required.')

    task_id = str(uuid.uuid4())
    execute("""
        INSERT INTO maintenance_tasks (id, home_id, appliance_id, title, description,
                                       frequency_days, category, priority, purchase_url,
                                       purchase_item, is_custom)
        VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, 1)
    """, [task_id, home['id'], appliance_id, title, description,
          int(frequency_days), category, priority, purchase_url, purchase_item])

    resp = redirect('/maintenance')
    flash(request, resp, f'Task "{title}" created.', 'success')
    return resp


@app.route('/maintenance/<id>/edit')
def maintenance_edit_page(request, id):
    task = query_one("SELECT * FROM maintenance_tasks WHERE id = ?", [id])
    if not task:
        return redirect('/maintenance')

    home = get_user_home(request.user['id'])
    appliances = query_all(
        "SELECT id, name FROM appliances WHERE home_id = ? ORDER BY name", [home['id']]
    ) if home else []

    return app.render(request, 'maintenance_form.html',
                      active_page='maintenance', task=task,
                      categories=MAINTENANCE_CATEGORIES,
                      priorities=PRIORITIES,
                      appliances=appliances)


@app.route('/maintenance/<id>/edit', methods=['POST'])
def maintenance_edit_submit(request, id):
    task = query_one("SELECT * FROM maintenance_tasks WHERE id = ?", [id])
    if not task:
        return redirect('/maintenance')

    title = request.form.get('title', '').strip()
    description = request.form.get('description', '').strip()
    frequency_days = request.form.get('frequency_days', '90').strip()
    priority = request.form.get('priority', 'medium')
    category = request.form.get('category', 'other')
    appliance_id = request.form.get('appliance_id', '').strip() or None
    purchase_item = request.form.get('purchase_item', '').strip()
    purchase_url = request.form.get('purchase_url', '').strip()

    if not title:
        return app.render(request, 'maintenance_form.html',
                          active_page='maintenance', task=request.form,
                          categories=MAINTENANCE_CATEGORIES,
                          priorities=PRIORITIES, appliances=[],
                          error='Task name is required.')

    execute("""
        UPDATE maintenance_tasks SET title=?, description=?, frequency_days=?,
        priority=?, category=?, appliance_id=?, purchase_url=?, purchase_item=?
        WHERE id=?
    """, [title, description, int(frequency_days), priority, category,
          appliance_id, purchase_url, purchase_item, id])

    resp = redirect('/maintenance')
    flash(request, resp, f'Task "{title}" updated.', 'success')
    return resp


@app.route('/maintenance/<id>/delete', methods=['POST'])
def maintenance_delete(request, id):
    task = query_one("SELECT title FROM maintenance_tasks WHERE id = ?", [id])
    if task:
        execute("DELETE FROM task_completions WHERE task_id = ?", [id])
        execute("DELETE FROM maintenance_tasks WHERE id = ?", [id])
        resp = redirect('/maintenance')
        flash(request, resp, f'Task "{task["title"]}" removed.', 'success')
        return resp
    return redirect('/maintenance')


@app.route('/maintenance/<id>/complete', methods=['POST'])
def maintenance_complete(request, id):
    task = query_one("SELECT * FROM maintenance_tasks WHERE id = ?", [id])
    if not task:
        return json_response({'error': 'Task not found'}, status=404)

    completion_id = str(uuid.uuid4())
    now = datetime.now(timezone.utc).isoformat()

    notes = ''
    cost = None
    if request.json_data:
        notes = request.json_data.get('notes', '')
        cost = request.json_data.get('cost')

    execute("""
        INSERT INTO task_completions (id, task_id, completed_at, notes, cost)
        VALUES (?, ?, ?, ?, ?)
    """, [completion_id, id, now, notes, cost])

    return json_response({'success': True, 'completion_id': completion_id})


# ============================================
# Vendors
# ============================================

@app.route('/vendors')
def vendors_list(request):
    home = get_user_home(request.user['id'])
    if not home:
        return redirect('/home/setup')

    vendors = query_all(
        "SELECT * FROM vendors WHERE home_id = ? ORDER BY name", [home['id']]
    )

    return app.render(request, 'vendors.html',
                      active_page='vendors', vendors=vendors)


@app.route('/vendors/add', methods=['POST'])
def vendor_add(request):
    home = get_user_home(request.user['id'])
    if not home:
        return redirect('/home/setup')

    vendor_id = str(uuid.uuid4())
    execute("""
        INSERT INTO vendors (id, home_id, name, category, phone, email,
                             website, address, rating, notes)
        VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
    """, [
        vendor_id, home['id'],
        request.form.get('name', '').strip(),
        request.form.get('category', 'other'),
        request.form.get('phone', '').strip(),
        request.form.get('email', '').strip(),
        request.form.get('website', '').strip(),
        request.form.get('address', '').strip(),
        int(request.form.get('rating', 0)),
        request.form.get('notes', '').strip(),
    ])

    resp = redirect('/vendors')
    flash(request, resp, 'Vendor added.', 'success')
    return resp


@app.route('/vendors/<id>/edit')
def vendor_edit_page(request, id):
    vendor = query_one("SELECT * FROM vendors WHERE id = ?", [id])
    if not vendor:
        return redirect('/vendors')
    return app.render(request, 'vendor_form.html',
                      active_page='vendors', vendor=vendor)


@app.route('/vendors/<id>/edit', methods=['POST'])
def vendor_edit_submit(request, id):
    vendor = query_one("SELECT * FROM vendors WHERE id = ?", [id])
    if not vendor:
        return redirect('/vendors')

    execute("""
        UPDATE vendors SET name=?, category=?, phone=?, email=?,
        website=?, address=?, rating=?, notes=? WHERE id=?
    """, [
        request.form.get('name', '').strip(),
        request.form.get('category', 'other'),
        request.form.get('phone', '').strip(),
        request.form.get('email', '').strip(),
        request.form.get('website', '').strip(),
        request.form.get('address', '').strip(),
        int(request.form.get('rating', 0)),
        request.form.get('notes', '').strip(),
        id
    ])

    resp = redirect('/vendors')
    flash(request, resp, 'Vendor updated.', 'success')
    return resp


@app.route('/vendors/<id>/delete', methods=['POST'])
def vendor_delete(request, id):
    execute("DELETE FROM vendors WHERE id = ?", [id])
    resp = redirect('/vendors')
    flash(request, resp, 'Vendor removed.', 'success')
    return resp


# ============================================
# Start Server
# ============================================

if __name__ == '__main__':
    init_db()
    app.run(host='0.0.0.0', port=8000)
