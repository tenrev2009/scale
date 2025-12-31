require 'sketchup.rb'

module JMD
  module JackScale

    class JackScaleTool

      # --- Constantes ---
      AXIS_X = 0
      AXIS_Y = 1
      AXIS_Z = 2

      COLOR_X = Sketchup::Color.new(255, 0, 0, 100) # Rouge semi-transparent
      COLOR_Y = Sketchup::Color.new(0, 255, 0, 100) # Vert semi-transparent
      COLOR_Z = Sketchup::Color.new(0, 0, 255, 100) # Bleu semi-transparent
      COLOR_HANDLE = Sketchup::Color.new(0, 200, 0) # Vert pour la poignée
      COLOR_STRETCH_LINES = Sketchup::Color.new(128, 128, 128, 150) # Gris pour les lignes d'étirement

      HANDLE_SIZE = 12 # Augmenté pour meilleure visibilité

      def initialize
        puts "JackScaleTool: initialize" # << DEBUG
        @selected_object = nil
        @bounds = nil
        @center = nil
        @current_axis = AXIS_X # Axe par défaut
        @section_plane_points = []
        @handle_position_world = nil
        @handle_screen_pos = nil

        @is_dragging = false
        @drag_start_point_world = nil
        @original_vertex_positions = {}
        @transformed_vertices_cache = []
        @active_operation_started = false
      end

      def activate
        puts "JackScaleTool: activate" # << DEBUG
        model = Sketchup.active_model
        selection = model.selection

        if selection.length != 1 || !(selection[0].is_a?(Sketchup::Group) || selection[0].is_a?(Sketchup::ComponentInstance))
          UI.messagebox("Veuillez sélectionner un seul groupe ou composant.")
          model.select_tool(nil)
          return
        end

        @selected_object = selection[0]
        puts "  Selected Object: #{@selected_object.typename}, ID: #{@selected_object.entityID}, Transformation: #{@selected_object.transformation.to_a}" # << DEBUG
        
        if !@selected_object.bounds.valid? || @selected_object.bounds.empty?
            UI.messagebox("L'objet sélectionné n'a pas de limites (bounds) valides ou est vide.")
            puts "  ERROR: Invalid or empty bounds for #{@selected_object.typename}" # << DEBUG
            model.select_tool(nil)
            return
        end

        @bounds = @selected_object.bounds 
        puts "  Object Bounds (local): w=#{@bounds.width.to_l}, d=#{@bounds.depth.to_l}, h=#{@bounds.height.to_l}" 
        puts "  Object Bounds center (local): #{@bounds.center.inspect}" 
        
        @center = @bounds.center.transform(@selected_object.transformation) 
        puts "  Object Center (world initial calc): #{@center.inspect}" 

        update_section_plane_and_handle
        model.active_view.invalidate
        Sketchup.status_text = "Jack Scale: Choisissez un axe (Flèches Gauche/Droite/Haut) et tirez la poignée."
        puts "JackScaleTool: activate completed" 
      end

      def deactivate(view)
        puts "JackScaleTool: deactivate" 
        view.invalidate if @selected_object
        Sketchup.status_text = ""
      end

      def resume(view)
        puts "JackScaleTool: resume" 
        view.invalidate
        Sketchup.status_text = "Jack Scale: Choisissez un axe (Flèches Gauche/Droite/Haut) et tirez la poignée."
      end

      def suspend(view)
        puts "JackScaleTool: suspend" 
        Sketchup.status_text = ""
      end

      def onCancel(reason, view)
        puts "JackScaleTool: onCancel, reason: #{reason}" 
        if @is_dragging && @active_operation_started
          Sketchup.active_model.abort_operation
          @active_operation_started = false
          puts "  Operation aborted" 
        end
        reset_tool_state
        view.invalidate
      end

      def reset_tool_state
        puts "JackScaleTool: reset_tool_state" 
        @is_dragging = false
        @original_vertex_positions.clear
        @transformed_vertices_cache.clear
        @active_operation_started = false
        update_section_plane_and_handle if @selected_object && @selected_object.valid? # S'assurer que l'objet est valide
        Sketchup.active_model.active_view.invalidate if Sketchup.active_model && Sketchup.active_model.active_view
      end

      def update_section_plane_and_handle
        puts "--- update_section_plane_and_handle ---" 
        unless @selected_object && @selected_object.valid?
            puts "  update_section_plane_and_handle: No valid selected object, returning." 
            @section_plane_points = []
            @handle_position_world = nil
            return
        end
        
        @bounds = @selected_object.bounds 
        if !@bounds.valid? || @bounds.empty?
            puts "  ERROR in update: Invalid or empty bounds for #{@selected_object.typename}" 
            @section_plane_points = []
            @handle_position_world = nil
            return
        end
        @center = @bounds.center.transform(@selected_object.transformation)
        puts "  Current Axis: #{@current_axis} (0=X, 1=Y, 2=Z)" 
        puts "  Recalculated Center (world for plane): #{@center.inspect}" 

        plane_normal_initial_global = case @current_axis
                                      when AXIS_X then X_AXIS
                                      when AXIS_Y then Y_AXIS
                                      else Z_AXIS
                                      end
        
        plane_normal_world = @selected_object.transformation * plane_normal_initial_global
        
        puts "  Plane Normal (world, before normalize): #{plane_normal_world.inspect}, Length: #{plane_normal_world.length.to_l}" 
        
        if plane_normal_world.length < 1e-6 
            puts "  ERROR: Plane normal (world) is (or is close to) a zero vector! Length: #{plane_normal_world.length.to_l}" 
            @section_plane_points = []
            @handle_position_world = nil
            return
        end
        plane_normal_world.normalize!
        puts "  Plane Normal (world, normalized): #{plane_normal_world.inspect}, Length: #{plane_normal_world.length.to_l}" 
        @section_plane_definition = [@center, plane_normal_world] 

        bb_w = @bounds.width  
        bb_d = @bounds.depth  
        bb_h = @bounds.height 
        
        approx_scale_factor_x = @selected_object.transformation.xaxis.length 
        approx_scale_factor_y = @selected_object.transformation.yaxis.length 
        approx_scale_factor_z = @selected_object.transformation.zaxis.length 
        
        world_dims_approx = [bb_w * approx_scale_factor_x, bb_d * approx_scale_factor_y, bb_h * approx_scale_factor_z]
        
        min_dimension_threshold = 0.001.inch 
        
        current_max_world_dim = world_dims_approx.max > min_dimension_threshold ? world_dims_approx.max : 10.inch
        size = current_max_world_dim
        size = [size, 2.inch].max # Assurer une taille minimale pour le plan visuel
        size *= 1.5 
        puts "  Visual Plane Size (based on world dims approx): #{size.to_l}" 

        vec1, vec2 = get_plane_vectors(plane_normal_world) 
        puts "  Plane Vectors for drawing (world): vec1=#{vec1.inspect} (len: #{vec1.length.to_l}), vec2=#{vec2.inspect} (len: #{vec2.length.to_l})" 
        
        if vec1.length < 1e-6 || vec2.length < 1e-6
            puts "  ERROR: One of the plane drawing vectors is zero!" 
            @section_plane_points = []
            @handle_position_world = nil
            return
        end

        p1 = @center.offset(vec1, -size/2).offset(vec2, -size/2)
        p2 = @center.offset(vec1,  size/2).offset(vec2, -size/2)
        p3 = @center.offset(vec1,  size/2).offset(vec2,  size/2)
        p4 = @center.offset(vec1, -size/2).offset(vec2,  size/2)
        @section_plane_points = [p1, p2, p3, p4]
        puts "  Section Plane Visual Points (world): #{@section_plane_points.map(&:inspect).join(', ')}" 
        
        max_dist_from_center_along_normal = 0
        (0..7).each do |corner_index|
            corner_pt_local = @bounds.corner(corner_index) 
            corner_pt_world = corner_pt_local.transform(@selected_object.transformation) 
            vec_center_to_corner_world = corner_pt_world - @center
            dist_signed = vec_center_to_corner_world.dot(plane_normal_world)
            if dist_signed > max_dist_from_center_along_normal
                max_dist_from_center_along_normal = dist_signed
            end
        end
        puts "  Max positive dist of BB corner from center along plane normal (world): #{max_dist_from_center_along_normal.to_l}" 

        min_handle_offset_abs = [size * 0.05, 2.inch].max 
        
        effective_handle_offset = max_dist_from_center_along_normal > min_dimension_threshold ? max_dist_from_center_along_normal : min_handle_offset_abs
        puts "  Effective handle offset from center (world): #{effective_handle_offset.to_l}" 

        @handle_position_world = @center.offset(plane_normal_world, effective_handle_offset * 0.9) 
        puts "  Handle Position World: #{@handle_position_world.inspect}" 
        puts "--- update_section_plane_and_handle completed ---" 
      end

      def get_plane_vectors(normal_world) 
        if normal_world.parallel?(Z_AXIS) 
          vec1_world = X_AXIS.clone 
        else
          vec1_world = normal_world.cross(Z_AXIS) 
        end
        vec1_world.normalize! if vec1_world.length > 1e-6
        
        if vec1_world.length < 1e-6
            puts "  get_plane_vectors: vec1_world (world) became zero. Trying Y_AXIS." 
            vec1_world = Y_AXIS.clone 
            vec1_world.normalize! 
        end
        
        vec2_world = normal_world.cross(vec1_world)
        vec2_world.normalize! if vec2_world.length > 1e-6
        
        if vec1_world.length < 1e-6 || vec2_world.length < 1e-6
            puts "  ERROR in get_plane_vectors (world): vec1 or vec2 is zero. Normal: #{normal_world.inspect}" 
            v1 = X_AXIS.clone; v2 = Y_AXIS.clone
            if normal_world.parallel?(X_AXIS) then v1 = Y_AXIS.clone; v2 = Z_AXIS.clone; end
            if normal_world.parallel?(Y_AXIS) then v1 = X_AXIS.clone; v2 = Z_AXIS.clone; end
            return v1, v2
        end
        return vec1_world, vec2_world
      end

      def onKeyDown(key, repeat, flags, view)
        puts "JackScaleTool: onKeyDown, key: #{key}" 
        axis_changed = false
        if key == VK_LEFT || key == VK_RIGHT 
            if @current_axis == AXIS_X
                @current_axis = AXIS_Y
            elsif @current_axis == AXIS_Y
                @current_axis = AXIS_X
            else 
                @current_axis = AXIS_X
            end
            axis_changed = true
        elsif key == VK_UP || key == VK_DOWN 
             if @current_axis == AXIS_Z
                @current_axis = AXIS_X 
             else
                @current_axis = AXIS_Z
             end
            axis_changed = true
        end

        if axis_changed
          puts "  Axis changed to: #{@current_axis} (0=X, 1=Y, 2=Z)" 
          update_section_plane_and_handle
          Sketchup.status_text = "Axe changé: #{['X (Rouge local)', 'Y (Vert local)', 'Z (Bleu local)'][@current_axis]}"
          view.invalidate
          return true
        end
        false
      end

      def onLButtonDown(flags, x, y, view)
        puts "JackScaleTool: onLButtonDown at (#{x}, #{y})" 
        return unless @handle_position_world && @section_plane_definition 
        
        @handle_screen_pos = view.screen_coords(@handle_position_world) if @handle_position_world
        puts "  Handle screen pos: #{@handle_screen_pos.inspect}" 
        
        if @handle_screen_pos && (Geom::Point3d.new(x,y,0).distance(Geom::Point3d.new(@handle_screen_pos.x, @handle_screen_pos.y, 0)) < HANDLE_SIZE + 3) 
          @is_dragging = true
          puts "  Clicked on handle! Starting drag." 
          
          if @selected_object.is_a?(Sketchup::ComponentInstance) && !@selected_object.definition.group?
            if @selected_object.definition.count_instances > 1
              puts "  Making component instance unique." 
              @selected_object = @selected_object.make_unique
              Sketchup.active_model.selection.clear
              Sketchup.active_model.selection.add(@selected_object)
            end
          end

          Sketchup.active_model.start_operation("Jack Scale Resize", true, false, true) 
          @active_operation_started = true
          puts "  Operation 'Jack Scale Resize' started." 

          drag_line_world = [@center, @section_plane_definition[1]] 
          mouse_ray = view.pickray(x, y)
          closest_pts_array = Geom.closest_points(mouse_ray, drag_line_world)
          
          if closest_pts_array && closest_pts_array[1].is_a?(Geom::Point3d)
            @drag_start_point_world = closest_pts_array[1] 
          else
            puts "  ERROR onLButtonDown: Could not determine drag_start_point_world using closest_points." 
            # Fallback si closest_points échoue (rare, mais pour être sûr)
            ip = view.inputpoint(x, y)
            @drag_start_point_world = ip.position.project_to_line(drag_line_world) if ip && ip.valid?
            unless @drag_start_point_world
                Sketchup.active_model.abort_operation # Annuler si on ne peut pas démarrer le drag
                @active_operation_started = false
                @is_dragging = false
                puts "  Aborted operation due to failed drag start point calculation."
                return
            end
          end
          puts "  Drag start point world (projected on axis): #{@drag_start_point_world.inspect}" 

          @original_vertex_positions.clear
          @transformed_vertices_cache = get_vertices_to_transform(@selected_object, @section_plane_definition, @handle_position_world)
          
          @transformed_vertices_cache.each do |vertex_wrapper|
             @original_vertex_positions[vertex_wrapper] = vertex_wrapper.vertex.position.clone
          end
          
          Sketchup.status_text = "Glissez pour redimensionner."
        else
          puts "  Clicked outside handle." 
        end
        view.invalidate
      end
      
      def get_vertices_to_transform(instance, plane_def_world, handle_pos_world)
        puts "--- get_vertices_to_transform ---" 
        vertices_to_transform = []
        return vertices_to_transform unless instance && instance.valid? && plane_def_world && handle_pos_world

        definition = instance.definition
        plane_point_world = plane_def_world[0] 
        plane_normal_world = plane_def_world[1] 
        
        inv_trans = instance.transformation.inverse 
        
        local_plane_point = plane_point_world.transform(inv_trans)
        local_plane_normal = inv_trans * plane_normal_world 
        local_plane_normal.normalize! if local_plane_normal.length > 1e-6

        if local_plane_normal.length < 1e-6
            puts "  ERROR GVT: Local plane normal is zero vector." 
            return []
        end

        local_handle_pos = handle_pos_world.transform(inv_trans)
        
        handle_distance_to_plane_local = (local_handle_pos - local_plane_point).dot(local_plane_normal)
        puts "  GVT: Local Plane Point: #{local_plane_point.inspect}" 
        puts "  GVT: Local Plane Normal: #{local_plane_normal.inspect}" 
        puts "  GVT: Local Handle Pos: #{local_handle_pos.inspect}" 
        puts "  GVT: Handle distance to local plane: #{handle_distance_to_plane_local.to_l}" 

        # Utiliser une tolérance absolue pour "sur le plan" pour la robustesse initiale
        on_plane_tolerance_abs = 0.0001.inch 

        if handle_distance_to_plane_local.abs < on_plane_tolerance_abs
            puts "  WARNING GVT: Handle is very close to or on the local section plane. No vertices will be selected for scaling by this logic." 
            return [] 
        end
        
        handle_side_sign = handle_distance_to_plane_local > 0 ? 1 : -1

        definition.entities.grep(Sketchup::Edge) do |edge| 
            edge.vertices.each do |vertex|
                next unless vertex.valid? # S'assurer que le sommet est valide avant de le traiter
                
                # Vérifier si ce sommet a déjà été ajouté à la liste de transformation OU
                # s'il a déjà une position originale stockée (ce qui signifie qu'il est dans le cache)
                is_already_processed = @original_vertex_positions.any? { |vw_key, _| vw_key.vertex == vertex } || 
                                       vertices_to_transform.any? { |vw| vw.vertex == vertex }
                next if is_already_processed

                v_pos_local = vertex.position 
                vertex_distance_to_plane_local = (v_pos_local - local_plane_point).dot(local_plane_normal)
                
                is_on_handle_side_or_plane = false
                if handle_side_sign > 0 
                    is_on_handle_side_or_plane = vertex_distance_to_plane_local >= -on_plane_tolerance_abs
                else 
                    is_on_handle_side_or_plane = vertex_distance_to_plane_local <= on_plane_tolerance_abs
                end

                if is_on_handle_side_or_plane
                    vertices_to_transform << VertexWrapper.new(vertex, instance) 
                end
            end
        end
        puts "  GVT: Found #{vertices_to_transform.length} vertices to transform." 
        return vertices_to_transform
      end


      def onLButtonUp(flags, x, y, view)
        puts "JackScaleTool: onLButtonUp" 
        if @is_dragging
          puts "  Finishing drag." 
          apply_scaling(view, x, y, true) 
          
          @is_dragging = false
          
          Sketchup.status_text = "Jack Scale: Choisissez un axe ou tirez la poignée."
          update_section_plane_and_handle 
        end
        view.invalidate
      end

      def onMouseMove(flags, x, y, view)
        if @is_dragging && @active_operation_started 
          apply_scaling(view, x, y, false) 
          view.invalidate
        else
          if @handle_position_world && @handle_position_world.is_a?(Geom::Point3d) 
            begin
              @handle_screen_pos = view.screen_coords(@handle_position_world)
              if @handle_screen_pos && (Geom::Point3d.new(x,y,0).distance(Geom::Point3d.new(@handle_screen_pos.x, @handle_screen_pos.y, 0)) < HANDLE_SIZE + 3)
                Sketchup.status_text = "Tirez la poignée pour redimensionner."
              else
                Sketchup.status_text = "Jack Scale: Choisissez un axe (Flèches) ou tirez la poignée."
              end
            rescue ArgumentError 
                Sketchup.status_text = "Jack Scale: Erreur de position de la poignée."
            end
          else
             Sketchup.status_text = "Jack Scale: Initialisation..."
          end
        end
      end
      
      def apply_scaling(view, mouse_x, mouse_y, is_final_commit)
        return unless @is_dragging && @selected_object && @selected_object.valid? && @active_operation_started
        
        model = Sketchup.active_model
        definition = @selected_object.definition

        drag_line_world = [@center, @section_plane_definition[1]] 
        mouse_ray = view.pickray(mouse_x, mouse_y)
        closest_pts_array = Geom.closest_points(mouse_ray, drag_line_world)
        
        return unless closest_pts_array && closest_pts_array[1].is_a?(Geom::Point3d) 
        current_drag_point_world = closest_pts_array[1] 

        return unless @drag_start_point_world 

        drag_vector_world = current_drag_point_world - @drag_start_point_world
        scale_distance_world = drag_vector_world.dot(@section_plane_definition[1]) 
        
        original_lever_arm_length_world = (@drag_start_point_world - @center).dot(@section_plane_definition[1])

        if original_lever_arm_length_world.abs < 1e-5 
            puts "  ApplyScaling: Original lever arm length (world) is too small: #{original_lever_arm_length_world.to_l}. Cannot scale." 
            if is_final_commit && @active_operation_started
                model.abort_operation
                @active_operation_started = false
                puts "  ApplyScaling: Aborting operation due to small lever arm." 
            end
            return
        end
        
        new_lever_arm_length_world = original_lever_arm_length_world + scale_distance_world
        
        min_scale_factor_abs = 0.01 
        scale_factor = 1.0 
        if original_lever_arm_length_world.abs > 1e-6 
            if new_lever_arm_length_world.abs < min_scale_factor_abs * original_lever_arm_length_world.abs
                # Calcul du scale_factor pour atteindre la limite min_scale_factor_abs en respectant le signe
                target_length = new_lever_arm_length_world.sign * min_scale_factor_abs * original_lever_arm_length_world.abs
                scale_factor = target_length / original_lever_arm_length_world
            else
                scale_factor = new_lever_arm_length_world / original_lever_arm_length_world
            end
        end
        # puts "  ApplyScaling: Scale Factor = #{scale_factor}" # Peut être verbeux, logger moins souvent

        inv_obj_trans = @selected_object.transformation.inverse
        local_transform_origin = @center.transform(inv_obj_trans)
        local_scale_axis_vector = inv_obj_trans * @section_plane_definition[1] 
        local_scale_axis_vector.normalize! if local_scale_axis_vector.length > 1e-6

        if local_scale_axis_vector.length < 1e-6
            puts "  ApplyScaling: ERROR Local scale axis is zero vector." 
            return
        end

        vectors_for_transform = {} 
        @transformed_vertices_cache.each do |vertex_wrapper| 
            original_local_pos = @original_vertex_positions[vertex_wrapper] 
            
            vec_from_origin_local = original_local_pos - local_transform_origin
            
            component_along_axis_local = local_scale_axis_vector.clone
            component_along_axis_local.length = vec_from_origin_local.dot(local_scale_axis_vector) 
            
            component_perpendicular_local = vec_from_origin_local - component_along_axis_local
            
            scaled_component_along_axis_local = component_along_axis_local.clone
            scaled_component_along_axis_local.length *= scale_factor 
            
            new_local_pos = local_transform_origin + scaled_component_along_axis_local + component_perpendicular_local
            
            displacement_vector_local = new_local_pos - original_local_pos
            vectors_for_transform[vertex_wrapper.vertex] = displacement_vector_local
        end
        
        if vectors_for_transform.empty? && !@transformed_vertices_cache.empty?
             puts "  ApplyScaling: No displacement vectors generated, though vertices selected. Scale factor: #{scale_factor}" 
        end

        definition.transform_by_vectors(vectors_for_transform) unless vectors_for_transform.empty?
        
        definition.invalidate_bounds if definition.respond_to?(:invalidate_bounds)

        if is_final_commit
          if @active_operation_started
            model.commit_operation
            puts "  ApplyScaling: Operation committed." 
            @active_operation_started = false
          end
          @bounds = @selected_object.bounds 
        end

        if @handle_position_world && @drag_start_point_world
            @handle_position_world = @center.offset(@section_plane_definition[1], new_lever_arm_length_world * 0.9) 
        end
      end

      def draw(view)
        return unless @selected_object && @selected_object.valid? && @section_plane_points && @handle_position_world

        if @section_plane_points.length == 4 && !@section_plane_points.any?(&:nil?)
          plane_color = case @current_axis
                        when AXIS_X then COLOR_X
                        when AXIS_Y then COLOR_Y
                        else COLOR_Z
                        end
          view.drawing_color = plane_color
          view.draw(GL_QUADS, @section_plane_points)
          
          edge_color_vals = [plane_color.red/2, plane_color.green/2, plane_color.blue/2]
          edge_color_vals.map! { |c| [c, 0].max } 
          edge_color = Sketchup::Color.new(edge_color_vals[0], edge_color_vals[1], edge_color_vals[2])

          view.line_stipple = ""
          view.line_width = 1
          view.drawing_color = edge_color
          view.draw(GL_LINE_LOOP, @section_plane_points)
        end

        if @handle_position_world.is_a?(Geom::Point3d)
          begin
            @handle_screen_pos = view.screen_coords(@handle_position_world)
            if @handle_screen_pos 
                view.drawing_color = COLOR_HANDLE
                hs = HANDLE_SIZE / 2.0 # HANDLE_SIZE est maintenant 12
                points2d = [
                    Geom::Point3d.new(@handle_screen_pos.x - hs, @handle_screen_pos.y - hs, 0),
                    Geom::Point3d.new(@handle_screen_pos.x + hs, @handle_screen_pos.y - hs, 0),
                    Geom::Point3d.new(@handle_screen_pos.x + hs, @handle_screen_pos.y + hs, 0),
                    Geom::Point3d.new(@handle_screen_pos.x - hs, @handle_screen_pos.y + hs, 0)
                ]
                view.draw2d(GL_QUADS, points2d)
            end
          rescue ArgumentError => e 
            puts "Draw: Error calculating screen_coords for handle: #{e.message}" 
          end
        end

        if @is_dragging && @original_vertex_positions && !@original_vertex_positions.empty? && @selected_object.valid?
            view.line_stipple = "-" 
            view.line_width = 1
            view.drawing_color = COLOR_STRETCH_LINES
            instance_transform = @selected_object.transformation

            @transformed_vertices_cache.each do |vertex_wrapper|
                next unless vertex_wrapper.vertex.valid? 
                original_local_pos = @original_vertex_positions[vertex_wrapper]
                current_local_pos = vertex_wrapper.vertex.position 

                original_world_pos = original_local_pos.transform(instance_transform)
                current_world_pos = current_local_pos.transform(instance_transform)

                view.draw(GL_LINES, original_world_pos, current_world_pos)
            end
            view.line_stipple = ""
        end
      end

      class VertexWrapper
        attr_reader :vertex, :instance
        def initialize(vertex, instance)
          @vertex = vertex
          @instance = instance
        end

        def hash
          [@vertex.entityID, @instance.entityID].hash
        end

        def eql?(other)
          other.is_a?(VertexWrapper) &&
          self.vertex.entityID == other.vertex.entityID &&
          self.instance.entityID == other.instance.entityID
        end
        alias_method :==, :eql?
      end

    end # class JackScaleTool


    unless file_loaded?(__FILE__)
      cmd_jack_scale = UI::Command.new("Activer Jack Scale") do
        Sketchup.active_model.select_tool(JackScaleTool.new)
      end
      
      plugin_icon_dir = ""
      if defined?(JMD::JackScale::PLUGIN_DIR) && JMD::JackScale::PLUGIN_DIR
          plugin_icon_dir = File.join(JMD::JackScale::PLUGIN_DIR, "icons")
      else
          # Fallback si PLUGIN_DIR n'est pas accessible (devrait l'être via le loader)
          # Cela peut arriver si on recharge ce fichier directement sans passer par le loader.
          loader_file_path = File.expand_path(File.join(File.dirname(__FILE__), "..", "jack_scale_loader.rb"))
          if File.exist?(loader_file_path)
              # Tenter de charger le loader pour définir PLUGIN_DIR
              # Ceci est un peu un hack pour le développement direct.
              begin
                  # load loader_file_path # Attention, peut causer des re-définitions
              rescue LoadError
                  puts "Could not load loader to get PLUGIN_DIR"
              end
          end
          # Si PLUGIN_DIR est toujours indéfini, utiliser un chemin relatif
          plugin_icon_dir = File.join(File.dirname(__FILE__), "icons") unless defined?(JMD::JackScale::PLUGIN_DIR) && JMD::JackScale::PLUGIN_DIR
      end


      cmd_jack_scale.small_icon = File.join(plugin_icon_dir, "jack_scale_icon_16.png")
      cmd_jack_scale.large_icon = File.join(plugin_icon_dir, "jack_scale_icon_24.png")
      cmd_jack_scale.tooltip = "Jack Scale"
      cmd_jack_scale.status_bar_text = "Redimensionner une partie d'un groupe ou composant."
      cmd_jack_scale.menu_text = "Jack Scale"

      toolbar_jack_scale = UI::Toolbar.new "Jack Scale"
      toolbar_jack_scale.add_item cmd_jack_scale
      
      if toolbar_jack_scale.get_last_state == TB_NEVER_SHOWN || toolbar_jack_scale.get_last_state == TB_HIDDEN
        toolbar_jack_scale.show
      end

      file_loaded(__FILE__)
    end

  end # module JackScale
end # module JMD